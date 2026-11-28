-- 00141_marketplace_module.sql
-- Módulo de Marketplace integrado ao OrçaFácil:
-- 1. Coluna available_in_store na tabela inventory_items
-- 2. Índice otimizado para produtos disponíveis na loja
-- 3. Funções RPC públicas com segurança (SECURITY DEFINER) para:
--    - Obter dados da loja / organização
--    - Listar produtos elegíveis da loja
--    - Consultar cliente por CPF (sem expor terceiros)
--    - Auto-cadastro de cliente
--    - Geração segura de Ordem de Compra (validação de estoque no backend, recálculo de preços com base no banco)

-- 1. Adiciona flag "Disponibilizar na loja" na tabela de produtos
ALTER TABLE public.inventory_items
  ADD COLUMN IF NOT EXISTS available_in_store BOOLEAN NOT NULL DEFAULT false;

COMMENT ON COLUMN public.inventory_items.available_in_store IS 'Indica se o produto está liberado para exibição no catálogo público do Marketplace.';

-- 2. Índice para consultas rápidas dos produtos do Marketplace
CREATE INDEX IF NOT EXISTS idx_inventory_items_marketplace
  ON public.inventory_items (organization_id, available_in_store, is_active, can_sell)
  WHERE available_in_store = true AND is_active = true AND can_sell = true;

-- 3. Obter informações básicas da loja/organização para a página pública
CREATE OR REPLACE FUNCTION public.public_marketplace_get_store_info(
  p_org_id UUID DEFAULT NULL,
  p_slug TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_org RECORD;
BEGIN
  IF p_org_id IS NOT NULL THEN
    SELECT id, name, slug
    INTO v_org
    FROM public.organizations
    WHERE id = p_org_id AND is_active = true;
  ELSIF p_slug IS NOT NULL AND trim(p_slug) <> '' THEN
    SELECT id, name, slug
    INTO v_org
    FROM public.organizations
    WHERE lower(slug) = lower(trim(p_slug)) AND is_active = true;
  ELSE
    -- Seleciona a primeira organização ativa
    SELECT id, name, slug
    INTO v_org
    FROM public.organizations
    WHERE is_active = true
    ORDER BY created_at ASC
    LIMIT 1;
  END IF;

  IF v_org.id IS NULL THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'ORG_NOT_FOUND',
      'message', 'Loja ou organização não encontrada.'
    );
  END IF;

  RETURN jsonb_build_object(
    'success', true,
    'organization', jsonb_build_object(
      'id', v_org.id,
      'name', v_org.name,
      'slug', v_org.slug
    )
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.public_marketplace_get_store_info(UUID, TEXT) TO anon, authenticated;

-- 4. Listar produtos disponíveis na loja para a organização especificada
CREATE OR REPLACE FUNCTION public.public_marketplace_get_products(
  p_org_id UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_products JSONB;
BEGIN
  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'id', i.id,
        'name', i.name,
        'description', i.description,
        'category', i.category,
        'subcategory', i.subcategory,
        'brand', i.brand,
        'model', i.model,
        'unit', i.unit,
        'unitPrice', i.unit_price::text,
        'quantityOnHand', i.quantity_on_hand::text,
        'imagePath', i.image_path,
        'sku', i.sku
      )
      ORDER BY i.name ASC
    ),
    '[]'::jsonb
  )
  INTO v_products
  FROM public.inventory_items i
  WHERE i.organization_id = p_org_id
    AND i.available_in_store = true
    AND i.is_active = true
    AND i.can_sell = true
    AND i.deleted_at IS NULL
    AND i.quantity_on_hand > 0;

  RETURN jsonb_build_object(
    'success', true,
    'products', v_products
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.public_marketplace_get_products(UUID) TO anon, authenticated;

-- 5. Consulta de cliente por CPF (segura, apenas dados essenciais do cliente correspondente)
CREATE OR REPLACE FUNCTION public.public_marketplace_check_customer(
  p_org_id UUID,
  p_cpf TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_clean_cpf TEXT;
  v_customer RECORD;
BEGIN
  v_clean_cpf := regexp_replace(COALESCE(p_cpf, ''), '\D', '', 'g');

  IF length(v_clean_cpf) <> 11 THEN
    RETURN jsonb_build_object(
      'success', false,
      'found', false,
      'error', 'INVALID_CPF_LENGTH',
      'message', 'CPF deve conter 11 dígitos numéricos.'
    );
  END IF;

  SELECT id, name, document, phone, email, address, postal_code, address_number, notes
  INTO v_customer
  FROM public.customers
  WHERE organization_id = p_org_id
    AND regexp_replace(COALESCE(document, ''), '\D', '', 'g') = v_clean_cpf
  LIMIT 1;

  IF v_customer.id IS NULL THEN
    RETURN jsonb_build_object(
      'success', true,
      'found', false,
      'message', 'Não encontramos um cadastro com esse CPF. Deseja realizar seu cadastro?'
    );
  END IF;

  RETURN jsonb_build_object(
    'success', true,
    'found', true,
    'customer', jsonb_build_object(
      'id', v_customer.id,
      'name', v_customer.name,
      'document', v_customer.document,
      'phone', v_customer.phone,
      'email', v_customer.email,
      'address', v_customer.address,
      'postalCode', v_customer.postal_code,
      'addressNumber', v_customer.address_number,
      'notes', v_customer.notes
    )
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.public_marketplace_check_customer(UUID, TEXT) TO anon, authenticated;

-- 6. Cadastro de cliente pelo Marketplace (reutilizando tabela e campos oficiais de clientes)
CREATE OR REPLACE FUNCTION public.public_marketplace_register_customer(
  p_org_id UUID,
  p_customer JSONB
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_name TEXT;
  v_person_type TEXT;
  v_document TEXT;
  v_clean_doc TEXT;
  v_phone TEXT;
  v_email TEXT;
  v_address TEXT;
  v_postal_code TEXT;
  v_address_number TEXT;
  v_notes TEXT;
  v_new_id UUID;
  v_existing_id UUID;
BEGIN
  v_name := trim(COALESCE(p_customer->>'name', ''));
  v_person_type := COALESCE(p_customer->>'personType', 'individual');
  v_document := trim(COALESCE(p_customer->>'document', ''));
  v_clean_doc := regexp_replace(v_document, '\D', '', 'g');
  v_phone := trim(COALESCE(p_customer->>'phone', ''));
  v_email := trim(COALESCE(p_customer->>'email', ''));
  v_address := trim(COALESCE(p_customer->>'address', ''));
  v_postal_code := regexp_replace(COALESCE(p_customer->>'postalCode', ''), '\D', '', 'g');
  v_address_number := trim(COALESCE(p_customer->>'addressNumber', ''));
  v_notes := trim(COALESCE(p_customer->>'notes', ''));

  IF v_name = '' THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'NAME_REQUIRED',
      'message', 'O nome do cliente é obrigatório.'
    );
  END IF;

  IF length(v_clean_doc) <> 11 THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'INVALID_CPF',
      'message', 'Por favor, informe um CPF válido com 11 dígitos.'
    );
  END IF;

  -- Verifica se já existe cliente com esse CPF na organização
  SELECT id INTO v_existing_id
  FROM public.customers
  WHERE organization_id = p_org_id
    AND regexp_replace(COALESCE(document, ''), '\D', '', 'g') = v_clean_doc
  LIMIT 1;

  IF v_existing_id IS NOT NULL THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'CUSTOMER_ALREADY_EXISTS',
      'message', 'Já existe um cadastro com este CPF. Prossiga com a confirmação dos dados.'
    );
  END IF;

  INSERT INTO public.customers (
    organization_id,
    name,
    person_type,
    document,
    phone,
    email,
    address,
    postal_code,
    address_number,
    notes,
    created_at,
    updated_at
  ) VALUES (
    p_org_id,
    v_name,
    v_person_type::customer_type,
    v_clean_doc,
    NULLIF(v_phone, ''),
    NULLIF(v_email, ''),
    NULLIF(v_address, ''),
    NULLIF(v_postal_code, ''),
    NULLIF(v_address_number, ''),
    NULLIF(v_notes, ''),
    NOW(),
    NOW()
  )
  RETURNING id INTO v_new_id;

  RETURN jsonb_build_object(
    'success', true,
    'customer', jsonb_build_object(
      'id', v_new_id,
      'name', v_name,
      'document', v_clean_doc,
      'phone', v_phone,
      'email', v_email,
      'address', v_address,
      'postalCode', v_postal_code,
      'addressNumber', v_address_number,
      'notes', v_notes
    )
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.public_marketplace_register_customer(UUID, JSONB) TO anon, authenticated;

-- 7. Criar Ordem de Compra pelo Marketplace (Transacional, recalcula preços no DB, valida estoque)
CREATE OR REPLACE FUNCTION public.public_marketplace_create_order(
  p_org_id UUID,
  p_customer_id UUID,
  p_items JSONB,
  p_notes TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_cust RECORD;
  v_item JSONB;
  v_item_id UUID;
  v_requested_qty NUMERIC(12, 4);
  v_db_item RECORD;
  v_subtotal NUMERIC(12, 2) := 0.00;
  v_item_total NUMERIC(12, 2);
  v_order_num TEXT;
  v_quote_id UUID;
  v_sort_order INTEGER := 0;
  v_inserted_items JSONB := '[]'::jsonb;
BEGIN
  -- 7.1. Valida cliente
  SELECT id, name, document, phone, email
  INTO v_cust
  FROM public.customers
  WHERE id = p_customer_id AND organization_id = p_org_id;

  IF v_cust.id IS NULL THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'CUSTOMER_NOT_FOUND',
      'message', 'Cliente não encontrado nesta organização.'
    );
  END IF;

  IF p_items IS NULL OR jsonb_array_length(p_items) = 0 THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'EMPTY_CART',
      'message', 'O carrinho de compras está vazio.'
    );
  END IF;

  -- 7.2. Valida cada item contra o banco de dados (estoque, status, preço real)
  FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
  LOOP
    v_item_id := (v_item->>'inventoryItemId')::UUID;
    v_requested_qty := (v_item->>'quantity')::NUMERIC;

    IF v_requested_qty <= 0 THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'INVALID_QUANTITY',
        'message', 'A quantidade de cada produto deve ser maior que zero.'
      );
    END IF;

    -- Bloqueia a linha do produto no estoque para validação atômica
    SELECT id, name, unit, unit_price, quantity_on_hand, is_active, can_sell, available_in_store, deleted_at
    INTO v_db_item
    FROM public.inventory_items
    WHERE id = v_item_id AND organization_id = p_org_id
    FOR UPDATE;

    IF v_db_item.id IS NULL OR v_db_item.deleted_at IS NOT NULL THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'ITEM_NOT_FOUND',
        'message', 'Um dos produtos do carrinho não está mais disponível no catálogo.'
      );
    END IF;

    IF NOT v_db_item.is_active OR NOT v_db_item.can_sell OR NOT v_db_item.available_in_store THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'ITEM_UNAVAILABLE',
        'message', 'O produto "' || v_db_item.name || '" não está mais disponível para venda no Marketplace.'
      );
    END IF;

    IF v_db_item.quantity_on_hand < v_requested_qty THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'INSUFFICIENT_STOCK',
        'message', 'Estoque insuficiente para o produto "' || v_db_item.name || '". Quantidade disponível: ' || v_db_item.quantity_on_hand || ', solicitada: ' || v_requested_qty || '.'
      );
    END IF;

    -- Calcula total usando o preço oficial gravado no banco de dados
    v_item_total := round(v_requested_qty * v_db_item.unit_price, 2);
    v_subtotal := v_subtotal + v_item_total;
  END LOOP;

  -- 7.3. Gera número da ordem de compra
  v_order_num := 'MKP-' || to_char(NOW(), 'YYYY') || '-' || lpad(floor(random() * 900000 + 100000)::text, 6, '0');

  -- 7.4. Insere o cabeçalho da Ordem de Compra na tabela quotes
  INSERT INTO public.quotes (
    organization_id,
    customer_id,
    quote_number,
    status,
    subtotal,
    discount,
    total,
    notes,
    created_at,
    updated_at
  ) VALUES (
    p_org_id,
    p_customer_id,
    v_order_num,
    'draft',
    v_subtotal,
    0.00,
    v_subtotal,
    '[Pedido Marketplace] Recebido pela loja virtual aguardando processamento.' ||
      CASE WHEN p_notes IS NOT NULL AND trim(p_notes) <> '' THEN ' Obs: ' || trim(p_notes) ELSE '' END,
    NOW(),
    NOW()
  )
  RETURNING id INTO v_quote_id;

  -- 7.5. Insere os itens na tabela quote_items
  FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
  LOOP
    v_item_id := (v_item->>'inventoryItemId')::UUID;
    v_requested_qty := (v_item->>'quantity')::NUMERIC;
    v_sort_order := v_sort_order + 1;

    SELECT id, name, unit, unit_price
    INTO v_db_item
    FROM public.inventory_items
    WHERE id = v_item_id;

    v_item_total := round(v_requested_qty * v_db_item.unit_price, 2);

    INSERT INTO public.quote_items (
      organization_id,
      quote_id,
      description,
      quantity,
      unit_price,
      total,
      sort_order,
      inventory_item_id,
      unit,
      item_type
    ) VALUES (
      p_org_id,
      v_quote_id,
      v_db_item.name,
      v_requested_qty,
      v_db_item.unit_price,
      v_item_total,
      v_sort_order,
      v_db_item.id,
      v_db_item.unit,
      'product'
    );

    v_inserted_items := v_inserted_items || jsonb_build_object(
      'inventoryItemId', v_db_item.id,
      'description', v_db_item.name,
      'quantity', v_requested_qty,
      'unitPrice', v_db_item.unit_price::text,
      'total', v_item_total::text
    );
  END LOOP;

  -- Retorna resumo completo da Ordem de Compra gerada
  RETURN jsonb_build_object(
    'success', true,
    'order', jsonb_build_object(
      'id', v_quote_id,
      'quoteNumber', v_order_num,
      'status', 'draft',
      'statusLabel', 'Aguardando processamento',
      'customerId', v_cust.id,
      'customerName', v_cust.name,
      'customerDocument', v_cust.document,
      'subtotal', v_subtotal::text,
      'discount', '0.00',
      'total', v_subtotal::text,
      'createdAt', NOW(),
      'items', v_inserted_items
    )
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.public_marketplace_create_order(UUID, UUID, JSONB, TEXT) TO anon, authenticated;
