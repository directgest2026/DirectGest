-- 00144_complete_marketplace_ecommerce.sql
-- Implementação completa do E-commerce / Marketplace Integrado ao Estoque e Mercado Pago por Empresa (Multi-tenant)
--
-- Entidades e recursos criados/atualizados:
-- 1. Autenticação e endereço detalhado do cliente (customers)
-- 2. Configuração do Mercado Pago por empresa (organization_mercadopago_settings)
-- 3. Pedidos do Marketplace (marketplace_orders) com separação entre status financeiro e operacional
-- 4. Itens dos Pedidos com retrato comercial imutável (marketplace_order_items)
-- 5. Transações de Pagamento via Pix e Boleto (marketplace_payment_transactions)
-- 6. Reservas de Estoque com validade e liberação automática (marketplace_stock_reservations)
-- 7. Histórico/Linha do Tempo de Status e Auditoria (marketplace_order_status_history)
-- 8. Logs de Webhook do Marketplace com idempotência (marketplace_webhook_logs)
-- 9. Notificações do Cliente no Marketplace (marketplace_customer_notifications)
-- 10. Vinculação opcional de movimentação de estoque ao pedido do Marketplace (inventory_movements.marketplace_order_id)
-- 11. Políticas de Row Level Security (RLS) multi-tenant estritas e Funções RPC transacionais

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- ============================================================================
-- 1. EVOLUÇÃO DA TABELA DE CLIENTES (AUTENTICAÇÃO E ENDEREÇO COMPLETO)
-- ============================================================================
ALTER TABLE public.customers
  ADD COLUMN IF NOT EXISTS password_hash TEXT,
  ADD COLUMN IF NOT EXISTS street TEXT,
  ADD COLUMN IF NOT EXISTS neighborhood TEXT,
  ADD COLUMN IF NOT EXISTS city TEXT,
  ADD COLUMN IF NOT EXISTS state TEXT,
  ADD COLUMN IF NOT EXISTS complement TEXT;

CREATE INDEX IF NOT EXISTS idx_customers_org_email_lower
  ON public.customers (organization_id, lower(trim(email)))
  WHERE email IS NOT NULL AND trim(email) <> '';

CREATE INDEX IF NOT EXISTS idx_customers_org_clean_doc
  ON public.customers (organization_id, regexp_replace(COALESCE(document, ''), '[^0-9A-Za-z]', '', 'g'))
  WHERE document IS NOT NULL AND trim(document) <> '';

-- ============================================================================
-- 2. CONFIGURAÇÕES DO MERCADO PAGO POR EMPRESA (MULTI-TENANT)
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.organization_mercadopago_settings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id UUID NOT NULL UNIQUE REFERENCES public.organizations(id) ON DELETE CASCADE,
  access_token TEXT NOT NULL DEFAULT '',
  public_key TEXT NOT NULL DEFAULT '',
  webhook_secret TEXT NOT NULL DEFAULT '',
  account_id TEXT DEFAULT '',
  account_name TEXT DEFAULT '',
  account_email TEXT DEFAULT '',
  is_sandbox BOOLEAN NOT NULL DEFAULT false,
  notification_url TEXT NOT NULL DEFAULT 'https://controlesoft.vercel.app/api/mercadopago/marketplace-webhook',
  is_active BOOLEAN NOT NULL DEFAULT false,
  connection_verified BOOLEAN NOT NULL DEFAULT false,
  last_tested_at TIMESTAMPTZ,
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_org_mp_settings_org_id
  ON public.organization_mercadopago_settings(organization_id);

ALTER TABLE public.organization_mercadopago_settings ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Admins da empresa gerenciam config MP do Marketplace" ON public.organization_mercadopago_settings;
CREATE POLICY "Admins da empresa gerenciam config MP do Marketplace"
  ON public.organization_mercadopago_settings
  FOR ALL
  TO authenticated
  USING (
    public.is_org_member(organization_id, auth.uid())
    AND (
      public.get_user_organization_role(organization_id, auth.uid()) IN ('owner', 'admin')
      OR EXISTS (
        SELECT 1 FROM public.organization_member_dashboard_modules p
        WHERE p.organization_id = organization_mercadopago_settings.organization_id
          AND p.user_id = auth.uid()
          AND p.module_code = 'MOD-07'
      )
    )
  )
  WITH CHECK (
    public.is_org_member(organization_id, auth.uid())
    AND (
      public.get_user_organization_role(organization_id, auth.uid()) IN ('owner', 'admin')
      OR EXISTS (
        SELECT 1 FROM public.organization_member_dashboard_modules p
        WHERE p.organization_id = organization_mercadopago_settings.organization_id
          AND p.user_id = auth.uid()
          AND p.module_code = 'MOD-07'
      )
    )
  );

-- ============================================================================
-- 3. PEDIDOS DO MARKETPLACE (marketplace_orders)
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.marketplace_orders (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  customer_id UUID NOT NULL REFERENCES public.customers(id) ON DELETE RESTRICT,
  order_number TEXT NOT NULL,
  -- Retrato imutável dos dados do cliente no momento da compra
  customer_name TEXT NOT NULL,
  customer_document TEXT NOT NULL,
  customer_email TEXT,
  customer_phone TEXT,
  customer_address TEXT,
  customer_postal_code TEXT,
  customer_city TEXT,
  customer_state TEXT,
  customer_neighborhood TEXT,
  customer_street TEXT,
  customer_address_number TEXT,
  customer_complement TEXT,
  customer_notes TEXT,
  -- Valores financeiros
  subtotal NUMERIC(12, 2) NOT NULL DEFAULT 0.00 CHECK (subtotal >= 0),
  discount NUMERIC(12, 2) NOT NULL DEFAULT 0.00 CHECK (discount >= 0),
  shipping_amount NUMERIC(12, 2) NOT NULL DEFAULT 0.00 CHECK (shipping_amount >= 0),
  total NUMERIC(12, 2) NOT NULL DEFAULT 0.00 CHECK (total >= 0),
  items_count INTEGER NOT NULL DEFAULT 0 CHECK (items_count >= 0),
  -- Forma de pagamento: 'pix' | 'boleto'
  payment_method TEXT NOT NULL CHECK (payment_method IN ('pix', 'boleto')),
  -- Status do pagamento: 'pending', 'in_process', 'approved', 'rejected', 'cancelled', 'expired', 'refunded', 'in_dispute'
  payment_status TEXT NOT NULL DEFAULT 'pending' CHECK (
    payment_status IN ('pending', 'in_process', 'approved', 'rejected', 'cancelled', 'expired', 'refunded', 'in_dispute')
  ),
  -- Status operacional do pedido:
  -- 'awaiting_payment', 'payment_confirmed', 'in_separation', 'ready_for_pickup', 'shipped', 'completed', 'cancelled'
  order_status TEXT NOT NULL DEFAULT 'awaiting_payment' CHECK (
    order_status IN (
      'awaiting_payment',
      'payment_confirmed',
      'in_separation',
      'ready_for_pickup',
      'shipped',
      'completed',
      'cancelled'
    )
  ),
  stock_reserved BOOLEAN NOT NULL DEFAULT false,
  stock_deducted BOOLEAN NOT NULL DEFAULT false,
  stock_restored BOOLEAN NOT NULL DEFAULT false,
  cancellation_reason TEXT,
  cancelled_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  cancelled_at TIMESTAMPTZ,
  paid_at TIMESTAMPTZ,
  completed_at TIMESTAMPTZ,
  notes TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  CONSTRAINT uq_marketplace_orders_org_number UNIQUE (organization_id, order_number),
  CONSTRAINT uq_marketplace_orders_org_id UNIQUE (organization_id, id)
);

CREATE INDEX IF NOT EXISTS idx_mkp_orders_org_created
  ON public.marketplace_orders(organization_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_mkp_orders_org_status
  ON public.marketplace_orders(organization_id, order_status);
CREATE INDEX IF NOT EXISTS idx_mkp_orders_org_pay_status
  ON public.marketplace_orders(organization_id, payment_status);
CREATE INDEX IF NOT EXISTS idx_mkp_orders_customer
  ON public.marketplace_orders(organization_id, customer_id, created_at DESC);

-- ============================================================================
-- 4. ITENS DOS PEDIDOS DO MARKETPLACE (marketplace_order_items)
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.marketplace_order_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  order_id UUID NOT NULL REFERENCES public.marketplace_orders(id) ON DELETE CASCADE,
  inventory_item_id UUID NOT NULL REFERENCES public.inventory_items(id) ON DELETE RESTRICT,
  -- Retrato comercial no momento da compra
  product_code TEXT,
  product_name TEXT NOT NULL,
  product_description TEXT,
  unit TEXT NOT NULL DEFAULT 'UN',
  image_path TEXT,
  quantity NUMERIC(12, 4) NOT NULL CHECK (quantity > 0),
  unit_price NUMERIC(12, 2) NOT NULL CHECK (unit_price >= 0),
  discount NUMERIC(12, 2) NOT NULL DEFAULT 0.00 CHECK (discount >= 0),
  subtotal NUMERIC(12, 2) NOT NULL CHECK (subtotal >= 0),
  total NUMERIC(12, 2) NOT NULL CHECK (total >= 0),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_mkp_order_items_order
  ON public.marketplace_order_items(organization_id, order_id);
CREATE INDEX IF NOT EXISTS idx_mkp_order_items_product
  ON public.marketplace_order_items(organization_id, inventory_item_id);

-- ============================================================================
-- 5. TRANSAÇÕES DE PAGAMENTO DO MARKETPLACE (marketplace_payment_transactions)
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.marketplace_payment_transactions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  order_id UUID NOT NULL REFERENCES public.marketplace_orders(id) ON DELETE CASCADE,
  customer_id UUID NOT NULL REFERENCES public.customers(id) ON DELETE RESTRICT,
  mp_payment_id BIGINT UNIQUE,
  idempotency_key UUID NOT NULL UNIQUE DEFAULT gen_random_uuid(),
  payment_method TEXT NOT NULL CHECK (payment_method IN ('pix', 'boleto')),
  status TEXT NOT NULL DEFAULT 'pending' CHECK (
    status IN ('pending', 'in_process', 'approved', 'rejected', 'cancelled', 'expired', 'refunded', 'in_dispute')
  ),
  status_detail TEXT,
  amount NUMERIC(12, 2) NOT NULL CHECK (amount >= 0),
  qr_code TEXT,
  qr_code_base64 TEXT,
  ticket_url TEXT,
  boleto_url TEXT,
  boleto_barcode TEXT,
  external_reference TEXT,
  payer_name TEXT,
  payer_email TEXT,
  payer_document TEXT,
  requested_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  expires_at TIMESTAMPTZ,
  confirmed_at TIMESTAMPTZ,
  cancelled_at TIMESTAMPTZ,
  refunded_at TIMESTAMPTZ,
  raw_response JSONB DEFAULT '{}'::jsonb,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_mkp_pay_tx_org_order
  ON public.marketplace_payment_transactions(organization_id, order_id);
CREATE INDEX IF NOT EXISTS idx_mkp_pay_tx_mp_id
  ON public.marketplace_payment_transactions(mp_payment_id);

-- ============================================================================
-- 6. RESERVAS DE ESTOQUE DO MARKETPLACE (marketplace_stock_reservations)
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.marketplace_stock_reservations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  order_id UUID NOT NULL REFERENCES public.marketplace_orders(id) ON DELETE CASCADE,
  inventory_item_id UUID NOT NULL REFERENCES public.inventory_items(id) ON DELETE CASCADE,
  quantity NUMERIC(12, 4) NOT NULL CHECK (quantity > 0),
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'consumed', 'released', 'expired')),
  expires_at TIMESTAMPTZ NOT NULL,
  released_at TIMESTAMPTZ,
  consumed_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  CONSTRAINT uq_mkp_reservation_order_item UNIQUE (order_id, inventory_item_id)
);

CREATE INDEX IF NOT EXISTS idx_mkp_reservations_active
  ON public.marketplace_stock_reservations(organization_id, inventory_item_id, status, expires_at)
  WHERE status = 'active';

-- ============================================================================
-- 7. HISTÓRICO DE STATUS DO PEDIDO (marketplace_order_status_history)
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.marketplace_order_status_history (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  order_id UUID NOT NULL REFERENCES public.marketplace_orders(id) ON DELETE CASCADE,
  previous_order_status TEXT,
  new_order_status TEXT NOT NULL,
  previous_payment_status TEXT,
  new_payment_status TEXT NOT NULL,
  title TEXT NOT NULL,
  description TEXT,
  actor_type TEXT NOT NULL DEFAULT 'system' CHECK (actor_type IN ('customer', 'admin', 'webhook', 'system')),
  actor_user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  actor_name TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_mkp_order_history_order
  ON public.marketplace_order_status_history(organization_id, order_id, created_at ASC);

-- ============================================================================
-- 8. LOGS DE WEBHOOK DO MARKETPLACE (marketplace_webhook_logs)
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.marketplace_webhook_logs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id UUID REFERENCES public.organizations(id) ON DELETE SET NULL,
  order_id UUID REFERENCES public.marketplace_orders(id) ON DELETE SET NULL,
  mp_payment_id BIGINT,
  event_id TEXT,
  event_type TEXT,
  action TEXT,
  signature_valid BOOLEAN NOT NULL DEFAULT false,
  processed BOOLEAN NOT NULL DEFAULT false,
  idempotency_hash TEXT,
  result_message TEXT,
  payload JSONB DEFAULT '{}'::jsonb,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_mkp_webhook_logs_mp_id
  ON public.marketplace_webhook_logs(mp_payment_id);
CREATE INDEX IF NOT EXISTS idx_mkp_webhook_logs_org
  ON public.marketplace_webhook_logs(organization_id, created_at DESC);

-- ============================================================================
-- 9. NOTIFICAÇÕES DO CLIENTE NO MARKETPLACE (marketplace_customer_notifications)
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.marketplace_customer_notifications (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  customer_id UUID NOT NULL REFERENCES public.customers(id) ON DELETE CASCADE,
  order_id UUID REFERENCES public.marketplace_orders(id) ON DELETE CASCADE,
  title TEXT NOT NULL,
  message TEXT NOT NULL,
  event_type TEXT NOT NULL,
  is_read BOOLEAN NOT NULL DEFAULT false,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_mkp_cust_notifications
  ON public.marketplace_customer_notifications(organization_id, customer_id, created_at DESC);

-- ============================================================================
-- 10. VÍNCULO DE MOVIMENTAÇÃO DE ESTOQUE COM PEDIDOS DO MARKETPLACE
-- ============================================================================
ALTER TABLE public.inventory_movements
  ADD COLUMN IF NOT EXISTS marketplace_order_id UUID REFERENCES public.marketplace_orders(id) ON DELETE SET NULL;

CREATE INDEX IF NOT EXISTS idx_inventory_movements_mkp_order
  ON public.inventory_movements(organization_id, marketplace_order_id)
  WHERE marketplace_order_id IS NOT NULL;

-- Amplia constraint de movement_type para incluir 'marketplace_sale' e 'marketplace_return'
DO $$
BEGIN
  ALTER TABLE public.inventory_movements
    DROP CONSTRAINT IF EXISTS inventory_movements_movement_type_check;

  ALTER TABLE public.inventory_movements
    ADD CONSTRAINT inventory_movements_movement_type_check
    CHECK (movement_type IN (
      'initial', 'entry', 'exit', 'sale', 'purchase', 'return',
      'adjustment', 'loss', 'damaged', 'quote_approval', 'quote_edit', 'quote_cancellation',
      'marketplace_sale', 'marketplace_return'
    ));
EXCEPTION WHEN OTHERS THEN
  NULL;
END;
$$;

-- ============================================================================
-- 11. HABILITAÇÃO DE RLS E POLÍTICAS DE ISOLAMENTO MULTI-TENANT
-- ============================================================================
ALTER TABLE public.marketplace_orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.marketplace_order_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.marketplace_payment_transactions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.marketplace_stock_reservations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.marketplace_order_status_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.marketplace_webhook_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.marketplace_customer_notifications ENABLE ROW LEVEL SECURITY;

-- Função auxiliar para verificar se o membro da empresa tem acesso ao módulo Marketplace/Estoque/Vendas
CREATE OR REPLACE FUNCTION public.can_access_organization_marketplace(p_org_id UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, auth
AS $$
DECLARE
  v_role public.organization_role;
BEGIN
  IF auth.uid() IS NULL THEN
    RETURN FALSE;
  END IF;

  IF NOT public.is_org_member(p_org_id, auth.uid()) THEN
    RETURN FALSE;
  END IF;

  v_role := public.get_user_organization_role(p_org_id, auth.uid());
  IF v_role IN ('owner', 'admin') THEN
    RETURN TRUE;
  END IF;

  RETURN EXISTS (
    SELECT 1 FROM public.organization_member_dashboard_modules pm
    WHERE pm.organization_id = p_org_id
      AND pm.user_id = auth.uid()
      AND pm.module_code IN ('MOD-01', 'MOD-02')
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.can_access_organization_marketplace(UUID) TO authenticated;

-- Políticas para marketplace_orders
DROP POLICY IF EXISTS "Membros autorizados acessam pedidos da propria empresa" ON public.marketplace_orders;
CREATE POLICY "Membros autorizados acessam pedidos da propria empresa"
  ON public.marketplace_orders
  FOR ALL
  TO authenticated
  USING (public.can_access_organization_marketplace(organization_id))
  WITH CHECK (public.can_access_organization_marketplace(organization_id));

-- Políticas para marketplace_order_items
DROP POLICY IF EXISTS "Membros autorizados acessam itens de pedidos da propria empresa" ON public.marketplace_order_items;
CREATE POLICY "Membros autorizados acessam itens de pedidos da propria empresa"
  ON public.marketplace_order_items
  FOR ALL
  TO authenticated
  USING (public.can_access_organization_marketplace(organization_id))
  WITH CHECK (public.can_access_organization_marketplace(organization_id));

-- Políticas para marketplace_payment_transactions
DROP POLICY IF EXISTS "Membros autorizados acessam pagamentos da propria empresa" ON public.marketplace_payment_transactions;
CREATE POLICY "Membros autorizados acessam pagamentos da propria empresa"
  ON public.marketplace_payment_transactions
  FOR ALL
  TO authenticated
  USING (public.can_access_organization_marketplace(organization_id))
  WITH CHECK (public.can_access_organization_marketplace(organization_id));

-- Políticas para marketplace_stock_reservations
DROP POLICY IF EXISTS "Membros autorizados acessam reservas da propria empresa" ON public.marketplace_stock_reservations;
CREATE POLICY "Membros autorizados acessam reservas da propria empresa"
  ON public.marketplace_stock_reservations
  FOR ALL
  TO authenticated
  USING (public.can_access_organization_marketplace(organization_id))
  WITH CHECK (public.can_access_organization_marketplace(organization_id));

-- Políticas para marketplace_order_status_history
DROP POLICY IF EXISTS "Membros autorizados acessam historico da propria empresa" ON public.marketplace_order_status_history;
CREATE POLICY "Membros autorizados acessam historico da propria empresa"
  ON public.marketplace_order_status_history
  FOR ALL
  TO authenticated
  USING (public.can_access_organization_marketplace(organization_id))
  WITH CHECK (public.can_access_organization_marketplace(organization_id));

-- Políticas para marketplace_webhook_logs
DROP POLICY IF EXISTS "Admins acessam logs de webhook da propria empresa" ON public.marketplace_webhook_logs;
CREATE POLICY "Admins acessam logs de webhook da propria empresa"
  ON public.marketplace_webhook_logs
  FOR SELECT
  TO authenticated
  USING (
    organization_id IS NOT NULL
    AND public.can_access_organization_marketplace(organization_id)
  );

-- Políticas para marketplace_customer_notifications
DROP POLICY IF EXISTS "Membros autorizados acessam notificacoes de clientes da empresa" ON public.marketplace_customer_notifications;
CREATE POLICY "Membros autorizados acessam notificacoes de clientes da empresa"
  ON public.marketplace_customer_notifications
  FOR ALL
  TO authenticated
  USING (public.can_access_organization_marketplace(organization_id))
  WITH CHECK (public.can_access_organization_marketplace(organization_id));

GRANT ALL ON TABLE public.organization_mercadopago_settings TO authenticated, service_role;
GRANT ALL ON TABLE public.marketplace_orders TO authenticated, service_role;
GRANT ALL ON TABLE public.marketplace_order_items TO authenticated, service_role;
GRANT ALL ON TABLE public.marketplace_payment_transactions TO authenticated, service_role;
GRANT ALL ON TABLE public.marketplace_stock_reservations TO authenticated, service_role;
GRANT ALL ON TABLE public.marketplace_order_status_history TO authenticated, service_role;
GRANT ALL ON TABLE public.marketplace_webhook_logs TO authenticated, service_role;
GRANT ALL ON TABLE public.marketplace_customer_notifications TO authenticated, service_role;

-- Habilita Realtime para atualização instantânea do pagamento e status do pedido
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = 'marketplace_orders'
  ) THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.marketplace_orders;
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = 'marketplace_payment_transactions'
  ) THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.marketplace_payment_transactions;
  END IF;
EXCEPTION WHEN OTHERS THEN
  NULL;
END;
$$;

-- ============================================================================
-- 12. FUNÇÕES AUXILIARES DE RESERVA E DISPONIBILIDADE DE ESTOQUE
-- ============================================================================
CREATE OR REPLACE FUNCTION public.release_expired_marketplace_reservations(
  p_org_id UUID DEFAULT NULL
)
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_released_count INTEGER := 0;
  v_exp_order RECORD;
BEGIN
  -- 1. Marca reservas ativas cujo prazo venceu como 'expired'
  WITH updated_res AS (
    UPDATE public.marketplace_stock_reservations
    SET status = 'expired',
        released_at = NOW()
    WHERE status = 'active'
      AND expires_at <= NOW()
      AND (p_org_id IS NULL OR organization_id = p_org_id)
    RETURNING order_id, organization_id
  )
  SELECT COUNT(*) INTO v_released_count FROM updated_res;

  -- 2. Atualiza pedidos aguardando pagamento cujas transações venceram
  FOR v_exp_order IN
    SELECT o.id, o.organization_id, o.order_number, o.customer_id, o.order_status, o.payment_status
    FROM public.marketplace_orders o
    WHERE (p_org_id IS NULL OR o.organization_id = p_org_id)
      AND o.payment_status = 'pending'
      AND o.order_status = 'awaiting_payment'
      AND EXISTS (
        SELECT 1 FROM public.marketplace_payment_transactions pt
        WHERE pt.order_id = o.id
          AND pt.status = 'pending'
          AND pt.expires_at IS NOT NULL
          AND pt.expires_at <= NOW()
      )
      AND NOT EXISTS (
        SELECT 1 FROM public.marketplace_payment_transactions pt2
        WHERE pt2.order_id = o.id
          AND pt2.status IN ('approved', 'in_process')
      )
    FOR UPDATE SKIP LOCKED
  LOOP
    UPDATE public.marketplace_payment_transactions
    SET status = 'expired',
        status_detail = 'expired_by_timeout',
        updated_at = NOW()
    WHERE order_id = v_exp_order.id
      AND status = 'pending'
      AND expires_at <= NOW();

    UPDATE public.marketplace_stock_reservations
    SET status = 'expired',
        released_at = NOW()
    WHERE order_id = v_exp_order.id
      AND status = 'active';

    UPDATE public.marketplace_orders
    SET payment_status = 'expired',
        stock_reserved = false,
        updated_at = NOW()
    WHERE id = v_exp_order.id;

    INSERT INTO public.marketplace_order_status_history (
      organization_id, order_id,
      previous_order_status, new_order_status,
      previous_payment_status, new_payment_status,
      title, description, actor_type, actor_name
    ) VALUES (
      v_exp_order.organization_id, v_exp_order.id,
      v_exp_order.order_status, v_exp_order.order_status,
      v_exp_order.payment_status, 'expired',
      'Cobrança expirada',
      'O prazo de validade da cobrança expirou e a reserva temporária de estoque foi liberada.',
      'system', 'Sistema Automático'
    );
  END LOOP;

  RETURN v_released_count;
END;
$$;

GRANT EXECUTE ON FUNCTION public.release_expired_marketplace_reservations(UUID) TO anon, authenticated, service_role;

-- Calcula quantidade reservada ativa para um produto
CREATE OR REPLACE FUNCTION public.get_active_reserved_stock(
  p_org_id UUID,
  p_item_id UUID,
  p_exclude_order_id UUID DEFAULT NULL
)
RETURNS NUMERIC
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(SUM(r.quantity), 0)::NUMERIC(12, 4)
  FROM public.marketplace_stock_reservations r
  WHERE r.organization_id = p_org_id
    AND r.inventory_item_id = p_item_id
    AND r.status = 'active'
    AND r.expires_at > NOW()
    AND (p_exclude_order_id IS NULL OR r.order_id <> p_exclude_order_id);
$$;

GRANT EXECUTE ON FUNCTION public.get_active_reserved_stock(UUID, UUID, UUID) TO anon, authenticated, service_role;

-- ============================================================================
-- 13. ATUALIZAÇÃO DAS RPCS PÚBLICAS DO CATÁLOGO E INFORMAÇÕES DA LOJA
-- ============================================================================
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
  v_mp_active BOOLEAN := false;
  v_mp_public_key TEXT := '';
BEGIN
  IF p_org_id IS NOT NULL THEN
    SELECT id, name, slug, logo_url
    INTO v_org
    FROM public.organizations
    WHERE id = p_org_id AND is_active = true;
  ELSIF p_slug IS NOT NULL AND trim(p_slug) <> '' THEN
    SELECT id, name, slug, logo_url
    INTO v_org
    FROM public.organizations
    WHERE lower(slug) = lower(trim(p_slug)) AND is_active = true;
  ELSE
    SELECT id, name, slug, logo_url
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

  -- Verifica se a empresa possui integração ativa do Mercado Pago para o Marketplace
  SELECT
    (s.is_active AND length(trim(COALESCE(s.access_token, ''))) > 10),
    COALESCE(s.public_key, '')
  INTO v_mp_active, v_mp_public_key
  FROM public.organization_mercadopago_settings s
  WHERE s.organization_id = v_org.id;

  RETURN jsonb_build_object(
    'success', true,
    'organization', jsonb_build_object(
      'id', v_org.id,
      'name', v_org.name,
      'slug', v_org.slug,
      'logoUrl', v_org.logo_url,
      'onlinePaymentEnabled', COALESCE(v_mp_active, false),
      'mercadoPagoPublicKey', COALESCE(v_mp_public_key, '')
    )
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.public_marketplace_get_store_info(UUID, TEXT) TO anon, authenticated;

-- Lista produtos elegíveis descontando reservas ativas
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
  -- Libera reservas vencidas antes de calcular saldo disponível
  PERFORM public.release_expired_marketplace_reservations(p_org_id);

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'id', sub.id,
        'name', sub.name,
        'description', sub.description,
        'category', sub.category,
        'subcategory', sub.subcategory,
        'brand', sub.brand,
        'model', sub.model,
        'unit', sub.unit,
        'unitPrice', sub.effective_price::text,
        'originalPrice', sub.unit_price::text,
        'promotionalPrice', CASE WHEN sub.promotional_price IS NOT NULL AND sub.promotional_price > 0 AND sub.promotional_price < sub.unit_price THEN sub.promotional_price::text ELSE NULL END,
        'quantityOnHand', sub.available_qty::text,
        'imagePath', sub.image_path,
        'sku', sub.sku
      )
      ORDER BY sub.name ASC
    ),
    '[]'::jsonb
  )
  INTO v_products
  FROM (
    SELECT
      i.id,
      i.name,
      i.description,
      i.category,
      i.subcategory,
      i.brand,
      i.model,
      i.unit,
      i.unit_price,
      i.promotional_price,
      CASE
        WHEN i.promotional_price IS NOT NULL AND i.promotional_price > 0 AND i.promotional_price < i.unit_price
          THEN round(i.promotional_price, 2)
        ELSE round(i.unit_price, 2)
      END AS effective_price,
      GREATEST(0, i.quantity_on_hand - public.get_active_reserved_stock(p_org_id, i.id)) AS available_qty,
      i.image_path,
      i.sku
    FROM public.inventory_items i
    WHERE i.organization_id = p_org_id
      AND i.available_in_store = true
      AND i.is_active = true
      AND i.can_sell = true
      AND i.deleted_at IS NULL
      AND i.unit_price > 0
  ) sub
  WHERE sub.available_qty > 0;

  RETURN jsonb_build_object(
    'success', true,
    'products', v_products
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.public_marketplace_get_products(UUID) TO anon, authenticated;

-- ============================================================================
-- 14. CADASTRO, LOGIN E ATUALIZAÇÃO DE CLIENTE DO MARKETPLACE
-- ============================================================================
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
  v_clean_doc TEXT;
  v_customer RECORD;
BEGIN
  v_clean_doc := upper(regexp_replace(COALESCE(p_cpf, ''), '[.\-/ ]', '', 'g'));

  IF length(v_clean_doc) NOT IN (11, 14) THEN
    RETURN jsonb_build_object(
      'success', false,
      'found', false,
      'error', 'INVALID_DOCUMENT_LENGTH',
      'message', 'Informe um CPF (11 dígitos) ou CNPJ (14 caracteres) válido.'
    );
  END IF;

  IF length(v_clean_doc) = 11 AND NOT public.fn_validate_cpf_mathematical(v_clean_doc) THEN
    RETURN jsonb_build_object(
      'success', false,
      'found', false,
      'error', 'INVALID_CPF',
      'message', 'CPF inválido. Verifique os números informados.'
    );
  END IF;

  IF length(v_clean_doc) = 14 AND NOT public.fn_validate_cnpj_mathematical(v_clean_doc) THEN
    RETURN jsonb_build_object(
      'success', false,
      'found', false,
      'error', 'INVALID_CNPJ',
      'message', 'CNPJ inválido. Verifique os números informados.'
    );
  END IF;

  SELECT
    id, name, person_type, document, phone, email,
    address, postal_code, address_number, street, neighborhood, city, state, complement, notes,
    (password_hash IS NOT NULL AND length(password_hash) > 0) AS has_password
  INTO v_customer
  FROM public.customers
  WHERE organization_id = p_org_id
    AND upper(regexp_replace(COALESCE(document, ''), '[.\-/ ]', '', 'g')) = v_clean_doc
  LIMIT 1;

  IF v_customer.id IS NULL THEN
    RETURN jsonb_build_object(
      'success', true,
      'found', false,
      'message', 'Não encontramos um cadastro com este documento. Realize seu cadastro rápido para continuar.'
    );
  END IF;

  RETURN jsonb_build_object(
    'success', true,
    'found', true,
    'hasPassword', v_customer.has_password,
    'customer', jsonb_build_object(
      'id', v_customer.id,
      'name', v_customer.name,
      'personType', COALESCE(v_customer.person_type::text, CASE WHEN length(v_clean_doc) = 14 THEN 'company' ELSE 'individual' END),
      'document', v_customer.document,
      'phone', v_customer.phone,
      'email', v_customer.email,
      'address', v_customer.address,
      'postalCode', v_customer.postal_code,
      'addressNumber', v_customer.address_number,
      'street', v_customer.street,
      'neighborhood', v_customer.neighborhood,
      'city', v_customer.city,
      'state', v_customer.state,
      'complement', v_customer.complement,
      'notes', v_customer.notes,
      'hasPassword', v_customer.has_password
    )
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.public_marketplace_check_customer(UUID, TEXT) TO anon, authenticated;

-- Autenticação de cliente do Marketplace (por E-mail ou CPF/CNPJ + Senha)
CREATE OR REPLACE FUNCTION public.public_marketplace_login_customer(
  p_org_id UUID,
  p_identifier TEXT,
  p_password TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_clean_id TEXT;
  v_clean_doc TEXT;
  v_customer RECORD;
BEGIN
  v_clean_id := lower(trim(COALESCE(p_identifier, '')));
  v_clean_doc := upper(regexp_replace(COALESCE(p_identifier, ''), '[.\-/ ]', '', 'g'));

  IF v_clean_id = '' THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'IDENTIFIER_REQUIRED',
      'message', 'Informe seu e-mail ou CPF/CNPJ para entrar.'
    );
  END IF;

  IF p_password IS NULL OR trim(p_password) = '' THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'PASSWORD_REQUIRED',
      'message', 'Informe sua senha.'
    );
  END IF;

  SELECT *
  INTO v_customer
  FROM public.customers
  WHERE organization_id = p_org_id
    AND (
      (email IS NOT NULL AND lower(trim(email)) = v_clean_id)
      OR (
        length(v_clean_doc) IN (11, 14)
        AND upper(regexp_replace(COALESCE(document, ''), '[.\-/ ]', '', 'g')) = v_clean_doc
      )
    )
  LIMIT 1;

  IF v_customer.id IS NULL THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'CUSTOMER_NOT_FOUND',
      'message', 'Não encontramos uma conta com este e-mail ou CPF/CNPJ.'
    );
  END IF;

  -- Se o cliente já existia no OrçaFácil mas ainda não tinha senha definida, permite definir no primeiro acesso ou valida a senha existente
  IF v_customer.password_hash IS NULL OR trim(v_customer.password_hash) = '' THEN
    UPDATE public.customers
    SET password_hash = extensions.crypt(p_password, extensions.gen_salt('bf')),
        updated_at = NOW()
    WHERE id = v_customer.id;
  ELSIF v_customer.password_hash <> extensions.crypt(p_password, v_customer.password_hash) THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'INVALID_CREDENTIALS',
      'message', 'Senha incorreta. Confira sua senha ou recupere seu acesso.'
    );
  END IF;

  RETURN jsonb_build_object(
    'success', true,
    'customer', jsonb_build_object(
      'id', v_customer.id,
      'name', v_customer.name,
      'personType', COALESCE(v_customer.person_type::text, 'individual'),
      'document', v_customer.document,
      'phone', v_customer.phone,
      'email', v_customer.email,
      'address', v_customer.address,
      'postalCode', v_customer.postal_code,
      'addressNumber', v_customer.address_number,
      'street', v_customer.street,
      'neighborhood', v_customer.neighborhood,
      'city', v_customer.city,
      'state', v_customer.state,
      'complement', v_customer.complement,
      'notes', v_customer.notes,
      'hasPassword', true
    )
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.public_marketplace_login_customer(UUID, TEXT, TEXT) TO anon, authenticated;

-- Cadastro / Atualização de cliente pelo Marketplace com prevenção de duplicidade de e-mail e CPF/CNPJ
CREATE OR REPLACE FUNCTION public.public_marketplace_register_customer(
  p_org_id UUID,
  p_customer JSONB
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_customer_id UUID;
  v_name TEXT;
  v_person_type TEXT;
  v_document TEXT;
  v_clean_doc TEXT;
  v_phone TEXT;
  v_email TEXT;
  v_password TEXT;
  v_address TEXT;
  v_postal_code TEXT;
  v_address_number TEXT;
  v_street TEXT;
  v_neighborhood TEXT;
  v_city TEXT;
  v_state TEXT;
  v_complement TEXT;
  v_notes TEXT;
  v_existing_doc RECORD;
  v_existing_email RECORD;
  v_target_id UUID;
BEGIN
  v_customer_id := NULLIF(trim(COALESCE(p_customer->>'id', '')), '')::UUID;
  v_name := trim(COALESCE(p_customer->>'name', ''));
  v_document := trim(COALESCE(p_customer->>'document', ''));
  v_clean_doc := upper(regexp_replace(v_document, '[.\-/ ]', '', 'g'));
  v_person_type := COALESCE(NULLIF(trim(COALESCE(p_customer->>'personType', '')), ''), CASE WHEN length(v_clean_doc) = 14 THEN 'company' ELSE 'individual' END);
  v_phone := trim(COALESCE(p_customer->>'phone', ''));
  v_email := lower(trim(COALESCE(p_customer->>'email', '')));
  v_password := COALESCE(p_customer->>'password', '');
  v_postal_code := regexp_replace(COALESCE(p_customer->>'postalCode', ''), '\D', '', 'g');
  v_street := trim(COALESCE(p_customer->>'street', ''));
  v_neighborhood := trim(COALESCE(p_customer->>'neighborhood', ''));
  v_city := trim(COALESCE(p_customer->>'city', ''));
  v_state := upper(trim(COALESCE(p_customer->>'state', '')));
  v_address_number := trim(COALESCE(p_customer->>'addressNumber', ''));
  v_complement := trim(COALESCE(p_customer->>'complement', ''));
  v_address := trim(COALESCE(p_customer->>'address', ''));
  v_notes := trim(COALESCE(p_customer->>'notes', ''));

  IF v_address = '' AND v_street <> '' THEN
    v_address := v_street
      || CASE WHEN v_neighborhood <> '' THEN ', ' || v_neighborhood ELSE '' END
      || CASE WHEN v_city <> '' THEN ', ' || v_city ELSE '' END
      || CASE WHEN v_state <> '' THEN ' - ' || v_state ELSE '' END;
  END IF;

  IF v_name = '' THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'NAME_REQUIRED',
      'message', 'O nome completo ou razão social é obrigatório.'
    );
  END IF;

  IF v_person_type = 'individual' THEN
    IF NOT public.fn_validate_cpf_mathematical(v_clean_doc) THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'INVALID_CPF',
        'message', 'CPF inválido. Verifique os dígitos informados.'
      );
    END IF;
  ELSE
    IF NOT public.fn_validate_cnpj_mathematical(v_clean_doc) THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'INVALID_CNPJ',
        'message', 'CNPJ inválido. Verifique os dígitos informados.'
      );
    END IF;
  END IF;

  -- Verifica duplicidade de e-mail em outro cadastro da mesma organização
  IF v_email <> '' THEN
    SELECT id, name, document, (password_hash IS NOT NULL AND length(password_hash) > 0) AS has_pwd
    INTO v_existing_email
    FROM public.customers
    WHERE organization_id = p_org_id
      AND lower(trim(COALESCE(email, ''))) = v_email
      AND (v_customer_id IS NULL OR id <> v_customer_id)
      AND upper(regexp_replace(COALESCE(document, ''), '[.\-/ ]', '', 'g')) <> v_clean_doc
    LIMIT 1;

    IF v_existing_email.id IS NOT NULL THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'EMAIL_ALREADY_EXISTS',
        'message', 'Já existe uma conta cadastrada com este e-mail. Por favor, realize o login ou recupere sua senha.'
      );
    END IF;
  END IF;

  -- Verifica se já existe cliente com esse CPF/CNPJ na organização
  SELECT id, password_hash
  INTO v_existing_doc
  FROM public.customers
  WHERE organization_id = p_org_id
    AND upper(regexp_replace(COALESCE(document, ''), '[.\-/ ]', '', 'g')) = v_clean_doc
  LIMIT 1;

  IF v_existing_doc.id IS NOT NULL THEN
    -- Se não é uma atualização autenticada do próprio cliente e já possui senha cadastrada, orienta login
    IF v_customer_id IS NULL AND v_existing_doc.password_hash IS NOT NULL AND length(v_existing_doc.password_hash) > 0 THEN
      -- Se enviou a senha correta junto, autentica e atualiza
      IF v_password = '' OR v_existing_doc.password_hash <> extensions.crypt(v_password, v_existing_doc.password_hash) THEN
        RETURN jsonb_build_object(
          'success', false,
          'error', 'CUSTOMER_ALREADY_EXISTS',
          'message', 'Já existe um cadastro com este CPF/CNPJ. Realize login com sua senha para continuar.'
        );
      END IF;
    END IF;

    v_target_id := v_existing_doc.id;

    UPDATE public.customers
    SET
      name = v_name,
      person_type = v_person_type::public.customer_type,
      phone = COALESCE(NULLIF(v_phone, ''), phone),
      email = COALESCE(NULLIF(v_email, ''), email),
      address = COALESCE(NULLIF(v_address, ''), address),
      postal_code = COALESCE(NULLIF(v_postal_code, ''), postal_code),
      address_number = COALESCE(NULLIF(v_address_number, ''), address_number),
      street = COALESCE(NULLIF(v_street, ''), street),
      neighborhood = COALESCE(NULLIF(v_neighborhood, ''), neighborhood),
      city = COALESCE(NULLIF(v_city, ''), city),
      state = COALESCE(NULLIF(v_state, ''), state),
      complement = COALESCE(NULLIF(v_complement, ''), complement),
      notes = COALESCE(NULLIF(v_notes, ''), notes),
      password_hash = CASE
        WHEN length(trim(v_password)) >= 6 THEN extensions.crypt(v_password, extensions.gen_salt('bf'))
        ELSE password_hash
      END,
      updated_at = NOW()
    WHERE id = v_target_id;
  ELSE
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
      street,
      neighborhood,
      city,
      state,
      complement,
      notes,
      password_hash,
      created_at,
      updated_at
    ) VALUES (
      p_org_id,
      v_name,
      v_person_type::public.customer_type,
      v_clean_doc,
      NULLIF(v_phone, ''),
      NULLIF(v_email, ''),
      NULLIF(v_address, ''),
      NULLIF(v_postal_code, ''),
      NULLIF(v_address_number, ''),
      NULLIF(v_street, ''),
      NULLIF(v_neighborhood, ''),
      NULLIF(v_city, ''),
      NULLIF(v_state, ''),
      NULLIF(v_complement, ''),
      NULLIF(v_notes, ''),
      CASE WHEN length(trim(v_password)) >= 6 THEN extensions.crypt(v_password, extensions.gen_salt('bf')) ELSE NULL END,
      NOW(),
      NOW()
    )
    RETURNING id INTO v_target_id;
  END IF;

  RETURN jsonb_build_object(
    'success', true,
    'customer', jsonb_build_object(
      'id', v_target_id,
      'name', v_name,
      'personType', v_person_type,
      'document', v_clean_doc,
      'phone', v_phone,
      'email', v_email,
      'address', v_address,
      'postalCode', v_postal_code,
      'addressNumber', v_address_number,
      'street', v_street,
      'neighborhood', v_neighborhood,
      'city', v_city,
      'state', v_state,
      'complement', v_complement,
      'notes', v_notes,
      'hasPassword', true
    )
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.public_marketplace_register_customer(UUID, JSONB) TO anon, authenticated;

-- ============================================================================
-- 15. VALIDAÇÃO DE CARRINHO E CRIAÇÃO DE PEDIDO DO MARKETPLACE (COM RESERVA)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.public_marketplace_validate_cart(
  p_org_id UUID,
  p_items JSONB
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_item JSONB;
  v_item_id UUID;
  v_qty NUMERIC(12, 4);
  v_db_item RECORD;
  v_reserved NUMERIC(12, 4);
  v_available NUMERIC(12, 4);
  v_unit_price NUMERIC(12, 2);
  v_discount_unit NUMERIC(12, 2);
  v_subtotal NUMERIC(12, 2) := 0.00;
  v_discount_total NUMERIC(12, 2) := 0.00;
  v_total NUMERIC(12, 2) := 0.00;
  v_validated_items JSONB := '[]'::jsonb;
BEGIN
  PERFORM public.release_expired_marketplace_reservations(p_org_id);

  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'EMPTY_CART',
      'message', 'O carrinho de compras está vazio.'
    );
  END IF;

  FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
  LOOP
    v_item_id := (v_item->>'inventoryItemId')::UUID;
    v_qty := COALESCE((v_item->>'quantity')::NUMERIC, 0);

    IF v_qty <= 0 THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'INVALID_QUANTITY',
        'message', 'A quantidade de cada produto deve ser maior que zero.'
      );
    END IF;

    SELECT id, name, sku, description, unit, unit_price, promotional_price, quantity_on_hand,
           is_active, can_sell, available_in_store, deleted_at, image_path
    INTO v_db_item
    FROM public.inventory_items
    WHERE id = v_item_id AND organization_id = p_org_id;

    IF v_db_item.id IS NULL OR v_db_item.deleted_at IS NOT NULL THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'ITEM_NOT_FOUND',
        'message', 'Um dos produtos selecionados não existe mais no catálogo.'
      );
    END IF;

    IF NOT v_db_item.is_active OR NOT v_db_item.can_sell OR NOT v_db_item.available_in_store THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'ITEM_UNAVAILABLE',
        'message', 'O produto "' || v_db_item.name || '" não está mais habilitado para comercialização no Marketplace.'
      );
    END IF;

    v_reserved := public.get_active_reserved_stock(p_org_id, v_db_item.id);
    v_available := GREATEST(0, v_db_item.quantity_on_hand - v_reserved);

    IF v_available < v_qty THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'INSUFFICIENT_STOCK',
        'message', 'Estoque insuficiente para o produto "' || v_db_item.name || '". Disponível: ' || trim(to_char(v_available, 'FM999999990.####')) || ' ' || v_db_item.unit || '.'
      );
    END IF;

    v_unit_price := round(v_db_item.unit_price, 2);
    IF v_db_item.promotional_price IS NOT NULL AND v_db_item.promotional_price > 0 AND v_db_item.promotional_price < v_db_item.unit_price THEN
      v_discount_unit := round(v_db_item.unit_price - v_db_item.promotional_price, 2);
    ELSE
      v_discount_unit := 0.00;
    END IF;

    v_subtotal := v_subtotal + round(v_qty * v_unit_price, 2);
    v_discount_total := v_discount_total + round(v_qty * v_discount_unit, 2);

    v_validated_items := v_validated_items || jsonb_build_object(
      'inventoryItemId', v_db_item.id,
      'sku', v_db_item.sku,
      'name', v_db_item.name,
      'unit', v_db_item.unit,
      'quantity', v_qty,
      'unitPrice', v_unit_price,
      'discount', round(v_qty * v_discount_unit, 2),
      'subtotal', round(v_qty * v_unit_price, 2),
      'total', round(v_qty * (v_unit_price - v_discount_unit), 2),
      'availableStock', v_available
    );
  END LOOP;

  v_total := GREATEST(0.00, v_subtotal - v_discount_total);

  RETURN jsonb_build_object(
    'success', true,
    'subtotal', v_subtotal,
    'discount', v_discount_total,
    'total', v_total,
    'items', v_validated_items
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.public_marketplace_validate_cart(UUID, JSONB) TO anon, authenticated;

-- Criação transacional do Pedido no Marketplace (NÃO cria orçamento em quotes; cria em marketplace_orders com reserva de estoque)
CREATE OR REPLACE FUNCTION public.public_marketplace_create_checkout_order(
  p_org_id UUID,
  p_customer_id UUID,
  p_items JSONB,
  p_payment_method TEXT DEFAULT 'pix',
  p_customer_overrides JSONB DEFAULT '{}'::jsonb,
  p_notes TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_cust RECORD;
  v_mp_cfg RECORD;
  v_item JSONB;
  v_item_id UUID;
  v_requested_qty NUMERIC(12, 4);
  v_db_item RECORD;
  v_reserved NUMERIC(12, 4);
  v_available NUMERIC(12, 4);
  v_unit_price NUMERIC(12, 2);
  v_discount_unit NUMERIC(12, 2);
  v_item_subtotal NUMERIC(12, 2);
  v_item_discount NUMERIC(12, 2);
  v_item_total NUMERIC(12, 2);
  v_subtotal NUMERIC(12, 2) := 0.00;
  v_discount_total NUMERIC(12, 2) := 0.00;
  v_total NUMERIC(12, 2) := 0.00;
  v_items_count INTEGER := 0;
  v_order_num TEXT;
  v_order_id UUID;
  v_reservation_expiry TIMESTAMPTZ;
  v_inserted_items JSONB := '[]'::jsonb;
  v_cust_email TEXT;
  v_cust_phone TEXT;
  v_cust_postal TEXT;
  v_cust_street TEXT;
  v_cust_number TEXT;
  v_cust_neighborhood TEXT;
  v_cust_city TEXT;
  v_cust_state TEXT;
  v_cust_complement TEXT;
  v_cust_address TEXT;
BEGIN
  -- 1. Limpa reservas expiradas
  PERFORM public.release_expired_marketplace_reservations(p_org_id);

  IF p_payment_method NOT IN ('pix', 'boleto') THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'INVALID_PAYMENT_METHOD',
      'message', 'Forma de pagamento inválida. Selecione Pix ou Boleto bancário.'
    );
  END IF;

  -- 2. Verifica se a empresa possui integração do Mercado Pago ativa
  SELECT * INTO v_mp_cfg
  FROM public.organization_mercadopago_settings
  WHERE organization_id = p_org_id;

  IF v_mp_cfg.id IS NULL OR NOT v_mp_cfg.is_active OR length(trim(COALESCE(v_mp_cfg.access_token, ''))) < 10 THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'PAYMENT_GATEWAY_UNAVAILABLE',
      'message', 'O pagamento online está temporariamente indisponível para esta loja.'
    );
  END IF;

  -- 3. Valida cliente da organização
  SELECT * INTO v_cust
  FROM public.customers
  WHERE id = p_customer_id AND organization_id = p_org_id;

  IF v_cust.id IS NULL THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'CUSTOMER_NOT_FOUND',
      'message', 'Cliente não encontrado nesta empresa.'
    );
  END IF;

  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'EMPTY_CART',
      'message', 'O carrinho de compras está vazio.'
    );
  END IF;

  -- Mescla dados complementares informados no checkout e atualiza o cadastro do cliente
  v_cust_email := COALESCE(NULLIF(trim(COALESCE(p_customer_overrides->>'email', '')), ''), v_cust.email);
  v_cust_phone := COALESCE(NULLIF(trim(COALESCE(p_customer_overrides->>'phone', '')), ''), v_cust.phone);
  v_cust_postal := COALESCE(NULLIF(regexp_replace(COALESCE(p_customer_overrides->>'postalCode', ''), '\D', '', 'g'), ''), v_cust.postal_code);
  v_cust_street := COALESCE(NULLIF(trim(COALESCE(p_customer_overrides->>'street', '')), ''), v_cust.street);
  v_cust_number := COALESCE(NULLIF(trim(COALESCE(p_customer_overrides->>'addressNumber', '')), ''), v_cust.address_number);
  v_cust_neighborhood := COALESCE(NULLIF(trim(COALESCE(p_customer_overrides->>'neighborhood', '')), ''), v_cust.neighborhood);
  v_cust_city := COALESCE(NULLIF(trim(COALESCE(p_customer_overrides->>'city', '')), ''), v_cust.city);
  v_cust_state := COALESCE(NULLIF(upper(trim(COALESCE(p_customer_overrides->>'state', ''))), ''), v_cust.state);
  v_cust_complement := COALESCE(NULLIF(trim(COALESCE(p_customer_overrides->>'complement', '')), ''), v_cust.complement);
  v_cust_address := COALESCE(NULLIF(trim(COALESCE(p_customer_overrides->>'address', '')), ''), v_cust.address);

  IF (v_cust_address IS NULL OR v_cust_address = '') AND v_cust_street IS NOT NULL AND v_cust_street <> '' THEN
    v_cust_address := v_cust_street
      || CASE WHEN v_cust_number IS NOT NULL AND v_cust_number <> '' THEN ', nº ' || v_cust_number ELSE '' END
      || CASE WHEN v_cust_neighborhood IS NOT NULL AND v_cust_neighborhood <> '' THEN ' - ' || v_cust_neighborhood ELSE '' END
      || CASE WHEN v_cust_city IS NOT NULL AND v_cust_city <> '' THEN ', ' || v_cust_city ELSE '' END
      || CASE WHEN v_cust_state IS NOT NULL AND v_cust_state <> '' THEN '/' || v_cust_state ELSE '' END;
  END IF;

  UPDATE public.customers
  SET
    email = COALESCE(v_cust_email, email),
    phone = COALESCE(v_cust_phone, phone),
    postal_code = COALESCE(v_cust_postal, postal_code),
    street = COALESCE(v_cust_street, street),
    address_number = COALESCE(v_cust_number, address_number),
    neighborhood = COALESCE(v_cust_neighborhood, neighborhood),
    city = COALESCE(v_cust_city, city),
    state = COALESCE(v_cust_state, state),
    complement = COALESCE(v_cust_complement, complement),
    address = COALESCE(v_cust_address, address),
    updated_at = NOW()
  WHERE id = v_cust.id;

  -- 4. Bloqueia e valida cada produto no banco (estoque real - reservas ativas, preço oficial do banco)
  FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
  LOOP
    v_item_id := (v_item->>'inventoryItemId')::UUID;
    v_requested_qty := COALESCE((v_item->>'quantity')::NUMERIC, 0);

    IF v_requested_qty <= 0 THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'INVALID_QUANTITY',
        'message', 'A quantidade de cada item deve ser maior que zero.'
      );
    END IF;

    SELECT id, name, sku, description, unit, unit_price, promotional_price,
           quantity_on_hand, is_active, can_sell, available_in_store, deleted_at, image_path
    INTO v_db_item
    FROM public.inventory_items
    WHERE id = v_item_id AND organization_id = p_org_id
    FOR UPDATE;

    IF v_db_item.id IS NULL OR v_db_item.deleted_at IS NOT NULL THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'ITEM_NOT_FOUND',
        'message', 'Um dos produtos selecionados não está mais disponível no catálogo.'
      );
    END IF;

    IF NOT v_db_item.is_active OR NOT v_db_item.can_sell OR NOT v_db_item.available_in_store THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'ITEM_UNAVAILABLE',
        'message', 'O produto "' || v_db_item.name || '" não está mais habilitado para venda no Marketplace.'
      );
    END IF;

    v_reserved := public.get_active_reserved_stock(p_org_id, v_db_item.id);
    v_available := GREATEST(0, v_db_item.quantity_on_hand - v_reserved);

    IF v_available < v_requested_qty THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'INSUFFICIENT_STOCK',
        'message', 'Estoque insuficiente para o produto "' || v_db_item.name || '". Disponível: ' || trim(to_char(v_available, 'FM999999990.####')) || ', solicitado: ' || trim(to_char(v_requested_qty, 'FM999999990.####')) || '.'
      );
    END IF;

    v_unit_price := round(v_db_item.unit_price, 2);
    IF v_db_item.promotional_price IS NOT NULL AND v_db_item.promotional_price > 0 AND v_db_item.promotional_price < v_db_item.unit_price THEN
      v_discount_unit := round(v_db_item.unit_price - v_db_item.promotional_price, 2);
    ELSE
      v_discount_unit := 0.00;
    END IF;

    v_item_subtotal := round(v_requested_qty * v_unit_price, 2);
    v_item_discount := round(v_requested_qty * v_discount_unit, 2);
    v_item_total := GREATEST(0.00, v_item_subtotal - v_item_discount);

    v_subtotal := v_subtotal + v_item_subtotal;
    v_discount_total := v_discount_total + v_item_discount;
    v_total := v_total + v_item_total;
    v_items_count := v_items_count + 1;
  END LOOP;

  -- 5. Gera número único do pedido
  v_order_num := 'PED-' || to_char(NOW(), 'YYYYMMDD') || '-' || lpad(floor(random() * 900000 + 100000)::text, 6, '0');

  -- Prazo de reserva temporária: 30 minutos para Pix, 3 dias para Boleto
  IF p_payment_method = 'boleto' THEN
    v_reservation_expiry := NOW() + INTERVAL '3 days';
  ELSE
    v_reservation_expiry := NOW() + INTERVAL '30 minutes';
  END IF;

  -- 6. Insere o pedido na tabela marketplace_orders com status aguardando pagamento
  INSERT INTO public.marketplace_orders (
    organization_id,
    customer_id,
    order_number,
    customer_name,
    customer_document,
    customer_email,
    customer_phone,
    customer_address,
    customer_postal_code,
    customer_city,
    customer_state,
    customer_neighborhood,
    customer_street,
    customer_address_number,
    customer_complement,
    customer_notes,
    subtotal,
    discount,
    shipping_amount,
    total,
    items_count,
    payment_method,
    payment_status,
    order_status,
    stock_reserved,
    stock_deducted,
    notes
  ) VALUES (
    p_org_id,
    v_cust.id,
    v_order_num,
    v_cust.name,
    v_cust.document,
    v_cust_email,
    v_cust_phone,
    v_cust_address,
    v_cust_postal,
    v_cust_city,
    v_cust_state,
    v_cust_neighborhood,
    v_cust_street,
    v_cust_number,
    v_cust_complement,
    v_cust.notes,
    v_subtotal,
    v_discount_total,
    0.00,
    v_total,
    v_items_count,
    p_payment_method,
    'pending',
    'awaiting_payment',
    true,
    false,
    NULLIF(trim(COALESCE(p_notes, '')), '')
  )
  RETURNING id INTO v_order_id;

  -- 7. Insere os itens do pedido (retrato comercial) e registra as reservas de estoque
  FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
  LOOP
    v_item_id := (v_item->>'inventoryItemId')::UUID;
    v_requested_qty := (v_item->>'quantity')::NUMERIC;

    SELECT id, name, sku, description, unit, unit_price, promotional_price, image_path
    INTO v_db_item
    FROM public.inventory_items
    WHERE id = v_item_id AND organization_id = p_org_id;

    v_unit_price := round(v_db_item.unit_price, 2);
    IF v_db_item.promotional_price IS NOT NULL AND v_db_item.promotional_price > 0 AND v_db_item.promotional_price < v_db_item.unit_price THEN
      v_discount_unit := round(v_db_item.unit_price - v_db_item.promotional_price, 2);
    ELSE
      v_discount_unit := 0.00;
    END IF;

    v_item_subtotal := round(v_requested_qty * v_unit_price, 2);
    v_item_discount := round(v_requested_qty * v_discount_unit, 2);
    v_item_total := GREATEST(0.00, v_item_subtotal - v_item_discount);

    INSERT INTO public.marketplace_order_items (
      organization_id,
      order_id,
      inventory_item_id,
      product_code,
      product_name,
      product_description,
      unit,
      image_path,
      quantity,
      unit_price,
      discount,
      subtotal,
      total
    ) VALUES (
      p_org_id,
      v_order_id,
      v_db_item.id,
      v_db_item.sku,
      v_db_item.name,
      v_db_item.description,
      v_db_item.unit,
      v_db_item.image_path,
      v_requested_qty,
      v_unit_price,
      v_item_discount,
      v_item_subtotal,
      v_item_total
    );

    -- Reserva temporária do produto
    INSERT INTO public.marketplace_stock_reservations (
      organization_id,
      order_id,
      inventory_item_id,
      quantity,
      status,
      expires_at
    ) VALUES (
      p_org_id,
      v_order_id,
      v_db_item.id,
      v_requested_qty,
      'active',
      v_reservation_expiry
    )
    ON CONFLICT (order_id, inventory_item_id) DO UPDATE
    SET quantity = EXCLUDED.quantity,
        status = 'active',
        expires_at = EXCLUDED.expires_at;

    v_inserted_items := v_inserted_items || jsonb_build_object(
      'inventoryItemId', v_db_item.id,
      'productCode', v_db_item.sku,
      'description', v_db_item.name,
      'productDescription', v_db_item.description,
      'unit', v_db_item.unit,
      'imagePath', v_db_item.image_path,
      'quantity', v_requested_qty,
      'unitPrice', v_unit_price::text,
      'discount', v_item_discount::text,
      'subtotal', v_item_subtotal::text,
      'total', v_item_total::text
    );
  END LOOP;

  -- 8. Registra evento inicial na linha do tempo do pedido
  INSERT INTO public.marketplace_order_status_history (
    organization_id,
    order_id,
    previous_order_status,
    new_order_status,
    previous_payment_status,
    new_payment_status,
    title,
    description,
    actor_type,
    actor_name
  ) VALUES (
    p_org_id,
    v_order_id,
    NULL,
    'awaiting_payment',
    NULL,
    'pending',
    'Pedido realizado pelo cliente',
    'Pedido #' || v_order_num || ' criado no Marketplace com reserva temporária de estoque, aguardando confirmação do pagamento via ' ||
      CASE WHEN p_payment_method = 'pix' THEN 'Pix' ELSE 'Boleto bancário' END || '.',
    'customer',
    v_cust.name
  );

  -- 9. Registra notificação para o cliente e para a empresa
  INSERT INTO public.marketplace_customer_notifications (
    organization_id,
    customer_id,
    order_id,
    title,
    message,
    event_type
  ) VALUES (
    p_org_id,
    v_cust.id,
    v_order_id,
    'Pedido #' || v_order_num || ' realizado!',
    'Recebemos seu pedido e estamos aguardando a confirmação do pagamento para iniciar a separação.',
    'order_created'
  );

  INSERT INTO public.system_notifications (
    title,
    message,
    type,
    target_type,
    organization_id,
    is_active
  ) VALUES (
    'Novo Pedido no Marketplace: #' || v_order_num,
    'O cliente ' || v_cust.name || ' realizou um pedido de R$ ' || trim(to_char(v_total, 'FM999999990.00')) || ' (' || upper(p_payment_method) || ') aguardando confirmação de pagamento.',
    'info',
    'organization',
    p_org_id,
    true
  );

  RETURN jsonb_build_object(
    'success', true,
    'order', jsonb_build_object(
      'id', v_order_id,
      'orderNumber', v_order_num,
      'quoteNumber', v_order_num,
      'orderStatus', 'awaiting_payment',
      'paymentStatus', 'pending',
      'paymentMethod', p_payment_method,
      'status', 'awaiting_payment',
      'statusLabel', 'Aguardando pagamento',
      'customerId', v_cust.id,
      'customerName', v_cust.name,
      'customerDocument', v_cust.document,
      'customerEmail', v_cust_email,
      'customerPhone', v_cust_phone,
      'customerAddress', v_cust_address,
      'subtotal', v_subtotal::text,
      'discount', v_discount_total::text,
      'shippingAmount', '0.00',
      'total', v_total::text,
      'createdAt', NOW(),
      'items', v_inserted_items
    )
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.public_marketplace_create_checkout_order(UUID, UUID, JSONB, TEXT, JSONB, TEXT) TO anon, authenticated;

-- ============================================================================
-- 16. PROCESSAMENTO DE PAGAMENTO E BAIXA TRANSACIONAL DE ESTOQUE (IDEMPOTENTE)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.process_marketplace_payment_webhook(
  p_org_id UUID,
  p_order_id UUID,
  p_mp_payment_id BIGINT,
  p_mp_status TEXT,
  p_mp_status_detail TEXT DEFAULT NULL,
  p_raw_payment JSONB DEFAULT '{}'::jsonb
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order public.marketplace_orders%ROWTYPE;
  v_tx public.marketplace_payment_transactions%ROWTYPE;
  v_normalized_pay_status TEXT;
  v_next_order_status TEXT;
  v_item RECORD;
  v_stock RECORD;
  v_before_balance NUMERIC(12, 4);
  v_after_balance NUMERIC(12, 4);
  v_history_title TEXT;
  v_history_desc TEXT;
BEGIN
  -- 1. Bloqueia o pedido correspondente garantindo isolamento por empresa
  SELECT * INTO v_order
  FROM public.marketplace_orders
  WHERE id = p_order_id
    AND organization_id = p_org_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'ORDER_NOT_FOUND',
      'message', 'Pedido não encontrado para a empresa informada.'
    );
  END IF;

  -- Normaliza o status do Mercado Pago para os estados oficiais do sistema
  v_normalized_pay_status := CASE lower(COALESCE(p_mp_status, 'pending'))
    WHEN 'approved' THEN 'approved'
    WHEN 'authorized' THEN 'in_process'
    WHEN 'in_process' THEN 'in_process'
    WHEN 'in_mediation' THEN 'in_dispute'
    WHEN 'charged_back' THEN 'in_dispute'
    WHEN 'rejected' THEN 'rejected'
    WHEN 'cancelled' THEN 'cancelled'
    WHEN 'refunded' THEN 'refunded'
    WHEN 'expired' THEN 'expired'
    ELSE 'pending'
  END;

  -- 2. Verifica idempotência: se o pedido já teve pagamento confirmado e baixa de estoque realizada,
  -- ignora notificações repetidas de 'approved' ou fora de ordem ('pending', 'in_process')
  IF v_order.payment_status = 'approved' AND v_order.stock_deducted = true THEN
    IF v_normalized_pay_status IN ('approved', 'pending', 'in_process') THEN
      RETURN jsonb_build_object(
        'success', true,
        'idempotent', true,
        'message', 'Pagamento já confirmado e estoque previamente baixado.',
        'orderId', v_order.id,
        'orderStatus', v_order.order_status,
        'paymentStatus', v_order.payment_status
      );
    END IF;
  END IF;

  -- Se o pedido já está cancelado ou concluído e chega notificação atrasada de 'pending'/'in_process'
  IF v_order.order_status IN ('completed', 'cancelled') AND v_normalized_pay_status IN ('pending', 'in_process') THEN
    RETURN jsonb_build_object(
      'success', true,
      'idempotent', true,
      'message', 'Notificação fora de ordem ignorada para pedido finalizado.',
      'orderId', v_order.id,
      'orderStatus', v_order.order_status,
      'paymentStatus', v_order.payment_status
    );
  END IF;

  -- 3. Atualiza ou insere a transação de pagamento vinculada
  SELECT * INTO v_tx
  FROM public.marketplace_payment_transactions
  WHERE order_id = v_order.id
    AND organization_id = p_org_id
    AND (mp_payment_id = p_mp_payment_id OR mp_payment_id IS NULL)
  ORDER BY created_at DESC
  LIMIT 1
  FOR UPDATE;

  IF FOUND THEN
    UPDATE public.marketplace_payment_transactions
    SET
      mp_payment_id = COALESCE(p_mp_payment_id, mp_payment_id),
      status = v_normalized_pay_status,
      status_detail = COALESCE(p_mp_status_detail, status_detail),
      confirmed_at = CASE WHEN v_normalized_pay_status = 'approved' THEN COALESCE(confirmed_at, NOW()) ELSE confirmed_at END,
      cancelled_at = CASE WHEN v_normalized_pay_status IN ('cancelled', 'rejected', 'expired') THEN COALESCE(cancelled_at, NOW()) ELSE cancelled_at END,
      refunded_at = CASE WHEN v_normalized_pay_status = 'refunded' THEN COALESCE(refunded_at, NOW()) ELSE refunded_at END,
      raw_response = CASE WHEN p_raw_payment <> '{}'::jsonb THEN p_raw_payment ELSE raw_response END,
      updated_at = NOW()
    WHERE id = v_tx.id;
  ELSE
    INSERT INTO public.marketplace_payment_transactions (
      organization_id,
      order_id,
      customer_id,
      mp_payment_id,
      payment_method,
      status,
      status_detail,
      amount,
      confirmed_at,
      raw_response
    ) VALUES (
      p_org_id,
      v_order.id,
      v_order.customer_id,
      p_mp_payment_id,
      v_order.payment_method,
      v_normalized_pay_status,
      p_mp_status_detail,
      v_order.total,
      CASE WHEN v_normalized_pay_status = 'approved' THEN NOW() ELSE NULL END,
      p_raw_payment
    );
  END IF;

  v_next_order_status := v_order.order_status;

  -- ==========================================================================
  -- CENÁRIO A: PAGAMENTO APROVADO -> BAIXA TRANSACIONAL DE ESTOQUE
  -- ==========================================================================
  IF v_normalized_pay_status = 'approved' THEN
    IF NOT v_order.stock_deducted THEN
      -- Valida e efetiva a saída de cada item do pedido no estoque
      FOR v_item IN
        SELECT inventory_item_id, product_name, quantity, unit_price
        FROM public.marketplace_order_items
        WHERE order_id = v_order.id AND organization_id = p_org_id
        ORDER BY inventory_item_id
      LOOP
        SELECT * INTO v_stock
        FROM public.inventory_items
        WHERE id = v_item.inventory_item_id AND organization_id = p_org_id
        FOR UPDATE;

        IF NOT FOUND THEN
          RAISE EXCEPTION 'Produto "%" não encontrado no estoque durante confirmação do pedido.', v_item.product_name
            USING ERRCODE = 'P0002';
        END IF;

        IF v_stock.quantity_on_hand < v_item.quantity AND NOT v_stock.allow_negative_stock THEN
          -- Registra alerta de problema de estoque na confirmação
          INSERT INTO public.system_notifications (
            title, message, type, target_type, organization_id, is_active
          ) VALUES (
            'Alerta de Estoque no Pedido #' || v_order.order_number,
            'O pagamento do pedido #' || v_order.order_number || ' foi confirmado, mas o produto "' || v_item.product_name || '" estava com saldo insuficiente (' || v_stock.quantity_on_hand || '). Verifique imediatamente.',
            'urgent', 'organization', p_org_id, true
          );
          RAISE EXCEPTION 'INSUFFICIENT_STOCK: Estoque insuficiente para o produto "%".', v_item.product_name
            USING ERRCODE = 'P0001';
        END IF;

        v_before_balance := v_stock.quantity_on_hand;
        v_after_balance := v_before_balance - v_item.quantity;

        -- Usa a flag de segurança exigida pelo trigger prevent_direct_inventory_balance_change
        PERFORM set_config('jb.inventory_movement', 'on', true);
        UPDATE public.inventory_items
        SET quantity_on_hand = v_after_balance,
            updated_at = NOW()
        WHERE id = v_stock.id AND organization_id = p_org_id;
        PERFORM set_config('jb.inventory_movement', 'off', true);

        -- Registra no histórico oficial de movimentações do estoque (inventory_movements)
        INSERT INTO public.inventory_movements (
          organization_id,
          inventory_item_id,
          marketplace_order_id,
          movement_type,
          quantity,
          balance_before,
          balance_after,
          unit_price,
          reason,
          document_reference,
          moved_at
        ) VALUES (
          p_org_id,
          v_stock.id,
          v_order.id,
          'exit',
          v_item.quantity,
          v_before_balance,
          v_after_balance,
          v_item.unit_price,
          'Venda Marketplace - Pedido #' || v_order.order_number,
          v_order.order_number,
          NOW()
        );
      END LOOP;

      -- Marca reservas do pedido como consumidas
      UPDATE public.marketplace_stock_reservations
      SET status = 'consumed',
          consumed_at = NOW()
      WHERE order_id = v_order.id AND organization_id = p_org_id;
    END IF;

    IF v_order.order_status = 'awaiting_payment' THEN
      v_next_order_status := 'payment_confirmed';
    END IF;

    UPDATE public.marketplace_orders
    SET
      payment_status = 'approved',
      order_status = v_next_order_status,
      stock_reserved = false,
      stock_deducted = true,
      paid_at = COALESCE(paid_at, NOW()),
      updated_at = NOW()
    WHERE id = v_order.id;

    v_history_title := 'Pagamento aprovado';
    v_history_desc := 'Pagamento confirmado pelo Mercado Pago (Transação #' || COALESCE(p_mp_payment_id::text, 'N/A') || '). Baixa de estoque realizada automaticamente.';

    -- Notificações para o cliente e empresa
    INSERT INTO public.marketplace_customer_notifications (
      organization_id, customer_id, order_id, title, message, event_type
    ) VALUES (
      p_org_id, v_order.customer_id, v_order.id,
      'Pagamento Aprovado - Pedido #' || v_order.order_number,
      'Seu pagamento foi confirmado! Seu pedido já foi encaminhado para a empresa iniciar a separação.',
      'payment_approved'
    );

    INSERT INTO public.system_notifications (
      title, message, type, target_type, organization_id, is_active
    ) VALUES (
      'Pagamento Confirmado: Pedido #' || v_order.order_number,
      'O pagamento de R$ ' || trim(to_char(v_order.total, 'FM999999990.00')) || ' do cliente ' || v_order.customer_name || ' foi aprovado no Mercado Pago e o estoque foi atualizado.',
      'info', 'organization', p_org_id, true
    );

  -- ==========================================================================
  -- CENÁRIO B: PAGAMENTO REJEITADO / EXPIRADO / CANCELADO SEM APROVAÇÃO PRÉVIA
  -- ==========================================================================
  ELSIF v_normalized_pay_status IN ('rejected', 'expired', 'cancelled') THEN
    -- Libera reserva temporária de estoque
    UPDATE public.marketplace_stock_reservations
    SET status = CASE WHEN v_normalized_pay_status = 'expired' THEN 'expired' ELSE 'released' END,
        released_at = NOW()
    WHERE order_id = v_order.id
      AND organization_id = p_org_id
      AND status = 'active';

    IF v_normalized_pay_status = 'cancelled' THEN
      v_next_order_status := 'cancelled';
    END IF;

    UPDATE public.marketplace_orders
    SET
      payment_status = v_normalized_pay_status,
      order_status = v_next_order_status,
      stock_reserved = false,
      cancelled_at = CASE WHEN v_next_order_status = 'cancelled' THEN COALESCE(cancelled_at, NOW()) ELSE cancelled_at END,
      updated_at = NOW()
    WHERE id = v_order.id;

    v_history_title := CASE v_normalized_pay_status
      WHEN 'rejected' THEN 'Pagamento recusado'
      WHEN 'expired' THEN 'Cobrança expirada'
      ELSE 'Pagamento cancelado'
    END;
    v_history_desc := 'Status do pagamento atualizado pelo Mercado Pago: ' || v_normalized_pay_status || COALESCE(' (' || p_mp_status_detail || ')', '') || '. Reserva temporária liberada.';

    INSERT INTO public.marketplace_customer_notifications (
      organization_id, customer_id, order_id, title, message, event_type
    ) VALUES (
      p_org_id, v_order.customer_id, v_order.id,
      v_history_title || ' - Pedido #' || v_order.order_number,
      CASE v_normalized_pay_status
        WHEN 'rejected' THEN 'O pagamento do seu pedido foi recusado. Você pode acessar o pedido e gerar uma nova cobrança.'
        WHEN 'expired' THEN 'O prazo para pagamento expirou. Você pode solicitar uma nova cobrança na página do pedido.'
        ELSE 'A cobrança do pedido foi cancelada.'
      END,
      'payment_' || v_normalized_pay_status
    );

  -- ==========================================================================
  -- CENÁRIO C: PAGAMENTO REEMBOLSADO / ESTORNADO (DEVOLVE ESTOQUE UMA ÚNICA VEZ)
  -- ==========================================================================
  ELSIF v_normalized_pay_status = 'refunded' THEN
    IF v_order.stock_deducted AND NOT v_order.stock_restored THEN
      FOR v_item IN
        SELECT inventory_item_id, product_name, quantity, unit_price
        FROM public.marketplace_order_items
        WHERE order_id = v_order.id AND organization_id = p_org_id
        ORDER BY inventory_item_id
      LOOP
        SELECT * INTO v_stock
        FROM public.inventory_items
        WHERE id = v_item.inventory_item_id AND organization_id = p_org_id
        FOR UPDATE;

        IF FOUND THEN
          v_before_balance := v_stock.quantity_on_hand;
          v_after_balance := v_before_balance + v_item.quantity;

          PERFORM set_config('jb.inventory_movement', 'on', true);
          UPDATE public.inventory_items
          SET quantity_on_hand = v_after_balance,
              updated_at = NOW()
          WHERE id = v_stock.id AND organization_id = p_org_id;
          PERFORM set_config('jb.inventory_movement', 'off', true);

          INSERT INTO public.inventory_movements (
            organization_id,
            inventory_item_id,
            marketplace_order_id,
            movement_type,
            quantity,
            balance_before,
            balance_after,
            unit_price,
            reason,
            document_reference,
            moved_at
          ) VALUES (
            p_org_id,
            v_stock.id,
            v_order.id,
            'return',
            v_item.quantity,
            v_before_balance,
            v_after_balance,
            v_item.unit_price,
            'Estorno/Devolução Marketplace - Pedido #' || v_order.order_number,
            v_order.order_number,
            NOW()
          );
        END IF;
      END LOOP;
    END IF;

    v_next_order_status := 'cancelled';

    UPDATE public.marketplace_orders
    SET
      payment_status = 'refunded',
      order_status = 'cancelled',
      stock_reserved = false,
      stock_restored = CASE WHEN stock_deducted THEN true ELSE stock_restored END,
      cancelled_at = COALESCE(cancelled_at, NOW()),
      updated_at = NOW()
    WHERE id = v_order.id;

    v_history_title := 'Pagamento estornado e pedido cancelado';
    v_history_desc := 'O pagamento foi reembolsado ao comprador e os itens foram devolvidos ao estoque.';

    INSERT INTO public.marketplace_customer_notifications (
      organization_id, customer_id, order_id, title, message, event_type
    ) VALUES (
      p_org_id, v_order.customer_id, v_order.id,
      'Pagamento Reembolsado - Pedido #' || v_order.order_number,
      'O valor pago pelo seu pedido foi estornado pelo Mercado Pago.',
      'payment_refunded'
    );

  -- ==========================================================================
  -- CENÁRIO D: EM PROCESSAMENTO / EM DISPUTA / PENDENTE
  -- ==========================================================================
  ELSE
    UPDATE public.marketplace_orders
    SET
      payment_status = v_normalized_pay_status,
      updated_at = NOW()
    WHERE id = v_order.id;

    v_history_title := CASE v_normalized_pay_status
      WHEN 'in_process' THEN 'Pagamento em processamento'
      WHEN 'in_dispute' THEN 'Pagamento em disputa'
      ELSE 'Aguardando confirmação do pagamento'
    END;
    v_history_desc := 'Notificação recebida do Mercado Pago: status ' || v_normalized_pay_status || '.';
  END IF;

  -- Registra evento na linha do tempo se houve mudança de status
  IF v_order.payment_status IS DISTINCT FROM v_normalized_pay_status
     OR v_order.order_status IS DISTINCT FROM v_next_order_status THEN
    INSERT INTO public.marketplace_order_status_history (
      organization_id,
      order_id,
      previous_order_status,
      new_order_status,
      previous_payment_status,
      new_payment_status,
      title,
      description,
      actor_type,
      actor_name
    ) VALUES (
      p_org_id,
      v_order.id,
      v_order.order_status,
      v_next_order_status,
      v_order.payment_status,
      v_normalized_pay_status,
      v_history_title,
      v_history_desc,
      'webhook',
      'Mercado Pago Webhook'
    );
  END IF;

  RETURN jsonb_build_object(
    'success', true,
    'orderId', v_order.id,
    'orderNumber', v_order.order_number,
    'orderStatus', v_next_order_status,
    'paymentStatus', v_normalized_pay_status,
    'stockDeducted', (v_normalized_pay_status = 'approved' OR v_order.stock_deducted)
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.process_marketplace_payment_webhook(UUID, UUID, BIGINT, TEXT, TEXT, JSONB) TO authenticated, service_role, anon;

-- ============================================================================
-- 17. GESTÃO ADMINISTRATIVA DE STATUS OPERACIONAL E CANCELAMENTO DE PEDIDOS
-- ============================================================================
CREATE OR REPLACE FUNCTION public.admin_update_marketplace_order_status(
  p_org_id UUID,
  p_order_id UUID,
  p_new_status TEXT,
  p_notes TEXT DEFAULT NULL,
  p_actor_name TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth
AS $$
DECLARE
  v_order public.marketplace_orders%ROWTYPE;
  v_status_label TEXT;
  v_notif_message TEXT;
BEGIN
  IF NOT public.can_access_organization_marketplace(p_org_id) THEN
    RAISE EXCEPTION 'Acesso negado: você não possui permissão para gerenciar pedidos desta empresa.'
      USING ERRCODE = '42501';
  END IF;

  IF p_new_status NOT IN (
    'awaiting_payment',
    'payment_confirmed',
    'in_separation',
    'ready_for_pickup',
    'shipped',
    'completed'
  ) THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'INVALID_STATUS',
      'message', 'Status operacional inválido.'
    );
  END IF;

  SELECT * INTO v_order
  FROM public.marketplace_orders
  WHERE id = p_order_id AND organization_id = p_org_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'ORDER_NOT_FOUND',
      'message', 'Pedido não encontrado nesta organização.'
    );
  END IF;

  IF v_order.order_status = 'cancelled' THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'ORDER_ALREADY_CANCELLED',
      'message', 'Não é possível alterar o status operacional de um pedido cancelado.'
    );
  END IF;

  -- REGRA DE TRANSIÇÃO OBRIGATÓRIA:
  -- Um pedido NÃO pode avançar para separação, retirada, envio ou conclusão enquanto o pagamento não estiver aprovado
  IF p_new_status IN ('payment_confirmed', 'in_separation', 'ready_for_pickup', 'shipped', 'completed')
     AND v_order.payment_status <> 'approved' THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'PAYMENT_NOT_APPROVED',
      'message', 'Este pedido ainda não possui pagamento aprovado. Não é permitido iniciar a separação ou envio com pagamento pendente.'
    );
  END IF;

  IF v_order.order_status = p_new_status THEN
    RETURN jsonb_build_object(
      'success', true,
      'message', 'O pedido já se encontra neste status.',
      'orderStatus', v_order.order_status
    );
  END IF;

  v_status_label := CASE p_new_status
    WHEN 'awaiting_payment' THEN 'Aguardando pagamento'
    WHEN 'payment_confirmed' THEN 'Pagamento confirmado'
    WHEN 'in_separation' THEN 'Pedido em separação'
    WHEN 'ready_for_pickup' THEN 'Pronto para retirada'
    WHEN 'shipped' THEN 'Pedido enviado'
    WHEN 'completed' THEN 'Pedido concluído'
    ELSE p_new_status
  END;

  UPDATE public.marketplace_orders
  SET
    order_status = p_new_status,
    completed_at = CASE WHEN p_new_status = 'completed' THEN NOW() ELSE completed_at END,
    updated_at = NOW()
  WHERE id = v_order.id;

  INSERT INTO public.marketplace_order_status_history (
    organization_id,
    order_id,
    previous_order_status,
    new_order_status,
    previous_payment_status,
    new_payment_status,
    title,
    description,
    actor_type,
    actor_user_id,
    actor_name
  ) VALUES (
    p_org_id,
    v_order.id,
    v_order.order_status,
    p_new_status,
    v_order.payment_status,
    v_order.payment_status,
    v_status_label,
    COALESCE(NULLIF(trim(COALESCE(p_notes, '')), ''), 'Status operacional atualizado pela equipe da empresa.'),
    'admin',
    auth.uid(),
    COALESCE(NULLIF(trim(COALESCE(p_actor_name, '')), ''), 'Equipe Administrativa')
  );

  v_notif_message := CASE p_new_status
    WHEN 'in_separation' THEN 'Seu pedido #' || v_order.order_number || ' iniciou a etapa de separação no estoque.'
    WHEN 'ready_for_pickup' THEN 'Seu pedido #' || v_order.order_number || ' já está separado e pronto para retirada!'
    WHEN 'shipped' THEN 'Seu pedido #' || v_order.order_number || ' foi enviado para entrega!'
    WHEN 'completed' THEN 'Seu pedido #' || v_order.order_number || ' foi concluído. Obrigado pela compra!'
    ELSE 'O status do seu pedido #' || v_order.order_number || ' foi atualizado para: ' || v_status_label || '.'
  END;

  INSERT INTO public.marketplace_customer_notifications (
    organization_id, customer_id, order_id, title, message, event_type
  ) VALUES (
    p_org_id, v_order.customer_id, v_order.id,
    v_status_label || ' - Pedido #' || v_order.order_number,
    v_notif_message || CASE WHEN p_notes IS NOT NULL AND trim(p_notes) <> '' THEN ' Obs: ' || trim(p_notes) ELSE '' END,
    'order_' || p_new_status
  );

  RETURN jsonb_build_object(
    'success', true,
    'orderId', v_order.id,
    'orderStatus', p_new_status,
    'statusLabel', v_status_label
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.admin_update_marketplace_order_status(UUID, UUID, TEXT, TEXT, TEXT) TO authenticated;

-- Cancelamento de Pedido (pelo cliente antes do pagamento ou pela empresa com estorno e devolução segura ao estoque)
CREATE OR REPLACE FUNCTION public.cancel_marketplace_order(
  p_org_id UUID,
  p_order_id UUID,
  p_reason TEXT,
  p_actor_type TEXT DEFAULT 'admin',
  p_actor_name TEXT DEFAULT NULL,
  p_refund_confirmed BOOLEAN DEFAULT false
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth
AS $$
DECLARE
  v_order public.marketplace_orders%ROWTYPE;
  v_item RECORD;
  v_stock RECORD;
  v_before_balance NUMERIC(12, 4);
  v_after_balance NUMERIC(12, 4);
  v_next_pay_status TEXT;
BEGIN
  IF p_actor_type = 'admin' AND auth.uid() IS NOT NULL THEN
    IF NOT public.can_access_organization_marketplace(p_org_id) THEN
      RAISE EXCEPTION 'Acesso negado para cancelar pedido desta organização.'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  IF trim(COALESCE(p_reason, '')) = '' THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'REASON_REQUIRED',
      'message', 'Informe o motivo do cancelamento.'
    );
  END IF;

  SELECT * INTO v_order
  FROM public.marketplace_orders
  WHERE id = p_order_id AND organization_id = p_org_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'ORDER_NOT_FOUND',
      'message', 'Pedido não encontrado.'
    );
  END IF;

  -- Idempotência: se já está cancelado e estoque já devolvido, não devolve duas vezes
  IF v_order.order_status = 'cancelled' THEN
    RETURN jsonb_build_object(
      'success', true,
      'idempotent', true,
      'message', 'Este pedido já foi cancelado anteriormente.',
      'orderStatus', v_order.order_status,
      'paymentStatus', v_order.payment_status
    );
  END IF;

  -- Cliente só pode cancelar diretamente se o pagamento ainda não foi aprovado
  IF p_actor_type = 'customer' AND v_order.payment_status = 'approved' THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'ALREADY_PAID',
      'message', 'O pagamento deste pedido já foi aprovado. Solicite o cancelamento e estorno diretamente com a empresa.'
    );
  END IF;

  -- Se o pagamento já foi aprovado e não houve confirmação de estorno pela API, bloqueia alteração manual simples
  IF v_order.payment_status = 'approved' AND NOT p_refund_confirmed THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'REFUND_REQUIRED',
      'message', 'Este pedido possui pagamento aprovado. O cancelamento exige o processamento do estorno no Mercado Pago.'
    );
  END IF;

  -- 1. Libera reservas ativas se houver
  UPDATE public.marketplace_stock_reservations
  SET status = 'released',
      released_at = NOW()
  WHERE order_id = v_order.id
    AND organization_id = p_org_id
    AND status = 'active';

  -- 2. Se houve baixa de estoque e ainda não houve devolução, devolve os produtos ao estoque com registro no histórico
  IF v_order.stock_deducted AND NOT v_order.stock_restored THEN
    FOR v_item IN
      SELECT inventory_item_id, product_name, quantity, unit_price
      FROM public.marketplace_order_items
      WHERE order_id = v_order.id AND organization_id = p_org_id
      ORDER BY inventory_item_id
    LOOP
      SELECT * INTO v_stock
      FROM public.inventory_items
      WHERE id = v_item.inventory_item_id AND organization_id = p_org_id
      FOR UPDATE;

      IF FOUND THEN
        v_before_balance := v_stock.quantity_on_hand;
        v_after_balance := v_before_balance + v_item.quantity;

        PERFORM set_config('jb.inventory_movement', 'on', true);
        UPDATE public.inventory_items
        SET quantity_on_hand = v_after_balance,
            updated_at = NOW()
        WHERE id = v_stock.id AND organization_id = p_org_id;
        PERFORM set_config('jb.inventory_movement', 'off', true);

        INSERT INTO public.inventory_movements (
          organization_id,
          inventory_item_id,
          marketplace_order_id,
          movement_type,
          quantity,
          balance_before,
          balance_after,
          unit_price,
          reason,
          document_reference,
          user_id,
          moved_at
        ) VALUES (
          p_org_id,
          v_stock.id,
          v_order.id,
          'return',
          v_item.quantity,
          v_before_balance,
          v_after_balance,
          v_item.unit_price,
          'Devolução por cancelamento no Marketplace - Pedido #' || v_order.order_number || ' (' || trim(p_reason) || ')',
          v_order.order_number,
          auth.uid(),
          NOW()
        );
      END IF;
    END LOOP;
  END IF;

  v_next_pay_status := CASE
    WHEN v_order.payment_status = 'approved' AND p_refund_confirmed THEN 'refunded'
    WHEN v_order.payment_status IN ('pending', 'in_process') THEN 'cancelled'
    ELSE v_order.payment_status
  END;

  UPDATE public.marketplace_payment_transactions
  SET
    status = v_next_pay_status,
    cancelled_at = COALESCE(cancelled_at, NOW()),
    refunded_at = CASE WHEN v_next_pay_status = 'refunded' THEN COALESCE(refunded_at, NOW()) ELSE refunded_at END,
    updated_at = NOW()
  WHERE order_id = v_order.id AND organization_id = p_org_id;

  UPDATE public.marketplace_orders
  SET
    order_status = 'cancelled',
    payment_status = v_next_pay_status,
    stock_reserved = false,
    stock_restored = CASE WHEN stock_deducted THEN true ELSE stock_restored END,
    cancellation_reason = trim(p_reason),
    cancelled_by = auth.uid(),
    cancelled_at = NOW(),
    updated_at = NOW()
  WHERE id = v_order.id;

  INSERT INTO public.marketplace_order_status_history (
    organization_id,
    order_id,
    previous_order_status,
    new_order_status,
    previous_payment_status,
    new_payment_status,
    title,
    description,
    actor_type,
    actor_user_id,
    actor_name
  ) VALUES (
    p_org_id,
    v_order.id,
    v_order.order_status,
    'cancelled',
    v_order.payment_status,
    v_next_pay_status,
    CASE WHEN v_next_pay_status = 'refunded' THEN 'Pedido cancelado com estorno do pagamento' ELSE 'Pedido cancelado' END,
    'Motivo: ' || trim(p_reason),
    CASE WHEN p_actor_type IN ('customer', 'admin', 'webhook', 'system') THEN p_actor_type ELSE 'admin' END,
    auth.uid(),
    COALESCE(NULLIF(trim(COALESCE(p_actor_name, '')), ''), CASE WHEN p_actor_type = 'customer' THEN v_order.customer_name ELSE 'Administração' END)
  );

  INSERT INTO public.marketplace_customer_notifications (
    organization_id, customer_id, order_id, title, message, event_type
  ) VALUES (
    p_org_id, v_order.customer_id, v_order.id,
    'Pedido #' || v_order.order_number || ' Cancelado',
    'Seu pedido foi cancelado. Motivo: ' || trim(p_reason) ||
      CASE WHEN v_next_pay_status = 'refunded' THEN '. O estorno do pagamento foi processado.' ELSE '' END,
    'order_cancelled'
  );

  INSERT INTO public.system_notifications (
    title, message, type, target_type, organization_id, is_active
  ) VALUES (
    'Pedido Marketplace Cancelado: #' || v_order.order_number,
    'O pedido #' || v_order.order_number || ' (' || v_order.customer_name || ') foi cancelado. Motivo: ' || trim(p_reason),
    'warning', 'organization', p_org_id, true
  );

  RETURN jsonb_build_object(
    'success', true,
    'orderId', v_order.id,
    'orderStatus', 'cancelled',
    'paymentStatus', v_next_pay_status,
    'stockRestored', (v_order.stock_deducted)
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.cancel_marketplace_order(UUID, UUID, TEXT, TEXT, TEXT, BOOLEAN) TO anon, authenticated, service_role;

-- ============================================================================
-- 18. CONSULTA DE PEDIDOS DO CLIENTE (ÁREA DO CLIENTE NO MARKETPLACE)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.public_marketplace_get_customer_orders(
  p_org_id UUID,
  p_customer_id UUID,
  p_customer_document TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_clean_doc TEXT;
  v_cust RECORD;
  v_orders JSONB;
  v_quotes JSONB;
  v_notifications JSONB;
BEGIN
  PERFORM public.release_expired_marketplace_reservations(p_org_id);

  v_clean_doc := upper(regexp_replace(COALESCE(p_customer_document, ''), '[.\-/ ]', '', 'g'));

  -- Garante que o customer_id pertence à organização e corresponde ao documento do cliente autenticado
  SELECT id, name, document
  INTO v_cust
  FROM public.customers
  WHERE id = p_customer_id
    AND organization_id = p_org_id
    AND upper(regexp_replace(COALESCE(document, ''), '[.\-/ ]', '', 'g')) = v_clean_doc;

  IF v_cust.id IS NULL THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'UNAUTHORIZED_CUSTOMER',
      'message', 'Sessão de cliente inválida para consultar pedidos.'
    );
  END IF;

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'id', o.id,
        'orderNumber', o.order_number,
        'createdAt', o.created_at,
        'updatedAt', o.updated_at,
        'paidAt', o.paid_at,
        'subtotal', o.subtotal,
        'discount', o.discount,
        'shippingAmount', o.shipping_amount,
        'total', o.total,
        'itemsCount', o.items_count,
        'paymentMethod', o.payment_method,
        'paymentStatus', o.payment_status,
        'orderStatus', o.order_status,
        'cancellationReason', o.cancellation_reason,
        'customerName', o.customer_name,
        'customerDocument', o.customer_document,
        'customerEmail', o.customer_email,
        'customerPhone', o.customer_phone,
        'customerAddress', o.customer_address,
        'customerPostalCode', o.customer_postal_code,
        'customerCity', o.customer_city,
        'customerState', o.customer_state,
        'customerNeighborhood', o.customer_neighborhood,
        'customerStreet', o.customer_street,
        'customerAddressNumber', o.customer_address_number,
        'customerComplement', o.customer_complement,
        'notes', o.notes,
        'items', COALESCE((
          SELECT jsonb_agg(
            jsonb_build_object(
              'id', i.id,
              'inventoryItemId', i.inventory_item_id,
              'productCode', i.product_code,
              'productName', i.product_name,
              'productDescription', i.product_description,
              'unit', i.unit,
              'imagePath', i.image_path,
              'quantity', i.quantity,
              'unitPrice', i.unit_price,
              'discount', i.discount,
              'subtotal', i.subtotal,
              'total', i.total
            )
          )
          FROM public.marketplace_order_items i
          WHERE i.order_id = o.id AND i.organization_id = p_org_id
        ), '[]'::jsonb),
        'latestTransaction', (
          SELECT jsonb_build_object(
            'id', pt.id,
            'mpPaymentId', pt.mp_payment_id,
            'paymentMethod', pt.payment_method,
            'status', pt.status,
            'statusDetail', pt.status_detail,
            'amount', pt.amount,
            'qrCode', pt.qr_code,
            'qrCodeBase64', pt.qr_code_base64,
            'ticketUrl', pt.ticket_url,
            'boletoUrl', pt.boleto_url,
            'boletoBarcode', pt.boleto_barcode,
            'requestedAt', pt.requested_at,
            'expiresAt', pt.expires_at,
            'confirmedAt', pt.confirmed_at
          )
          FROM public.marketplace_payment_transactions pt
          WHERE pt.order_id = o.id AND pt.organization_id = p_org_id
          ORDER BY pt.created_at DESC
          LIMIT 1
        ),
        'history', COALESCE((
          SELECT jsonb_agg(
            jsonb_build_object(
              'id', h.id,
              'previousOrderStatus', h.previous_order_status,
              'newOrderStatus', h.new_order_status,
              'previousPaymentStatus', h.previous_payment_status,
              'newPaymentStatus', h.new_payment_status,
              'title', h.title,
              'description', h.description,
              'createdAt', h.created_at
            )
            ORDER BY h.created_at ASC
          )
          FROM public.marketplace_order_status_history h
          WHERE h.order_id = o.id AND h.organization_id = p_org_id
        ), '[]'::jsonb)
      )
      ORDER BY o.created_at DESC
    ),
    '[]'::jsonb
  )
  INTO v_orders
  FROM public.marketplace_orders o
  WHERE o.organization_id = p_org_id
    AND o.customer_id = v_cust.id;

  -- Busca todos os orçamentos (propostas comerciais) gerados para este cliente nesta empresa
  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'id', q.id,
        'quoteNumber', q.quote_number,
        'status', q.status,
        'approvedBy', q.approved_by,
        'approvedAt', q.approved_at,
        'subtotal', q.subtotal::text,
        'discount', q.discount::text,
        'total', q.total::text,
        'validUntil', q.valid_until,
        'notes', q.notes,
        'createdAt', q.created_at,
        'updatedAt', q.updated_at,
        'items', COALESCE((
          SELECT jsonb_agg(
            jsonb_build_object(
              'id', qi.id,
              'description', qi.description,
              'quantity', qi.quantity::text,
              'unitPrice', qi.unit_price::text,
              'total', qi.total::text,
              'unit', qi.unit,
              'itemType', COALESCE(qi.item_type, 'product'),
              'sortOrder', qi.sort_order,
              'inventoryItemId', qi.inventory_item_id
            )
            ORDER BY qi.sort_order ASC, qi.created_at ASC
          )
          FROM public.quote_items qi
          WHERE qi.quote_id = q.id
        ), '[]'::jsonb)
      )
      ORDER BY q.created_at DESC
    ),
    '[]'::jsonb
  )
  INTO v_quotes
  FROM public.quotes q
  WHERE q.organization_id = p_org_id
    AND q.customer_id = v_cust.id;

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'id', n.id,
        'orderId', n.order_id,
        'title', n.title,
        'message', n.message,
        'eventType', n.event_type,
        'isRead', n.is_read,
        'createdAt', n.created_at
      )
      ORDER BY n.created_at DESC
    ),
    '[]'::jsonb
  )
  INTO v_notifications
  FROM public.marketplace_customer_notifications n
  WHERE n.organization_id = p_org_id
    AND n.customer_id = v_cust.id;

  RETURN jsonb_build_object(
    'success', true,
    'orders', v_orders,
    'quotes', v_quotes,
    'notifications', v_notifications
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.public_marketplace_get_customer_orders(UUID, UUID, TEXT) TO anon, authenticated;

-- Permite que o cliente autenticado no Marketplace aprove ou recuse um orçamento seu diretamente
CREATE OR REPLACE FUNCTION public.public_marketplace_respond_customer_quote(
  p_org_id UUID,
  p_customer_id UUID,
  p_customer_document TEXT,
  p_quote_id UUID,
  p_decision TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_clean_doc TEXT;
  v_cust RECORD;
  v_quote RECORD;
BEGIN
  v_clean_doc := upper(regexp_replace(COALESCE(p_customer_document, ''), '[.\-/ ]', '', 'g'));

  SELECT id, name, document
  INTO v_cust
  FROM public.customers
  WHERE id = p_customer_id
    AND organization_id = p_org_id
    AND upper(regexp_replace(COALESCE(document, ''), '[.\-/ ]', '', 'g')) = v_clean_doc;

  IF v_cust.id IS NULL THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'UNAUTHORIZED_CUSTOMER',
      'message', 'Sessão de cliente inválida para responder ao orçamento.'
    );
  END IF;

  IF p_decision NOT IN ('approve', 'reject') THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'INVALID_DECISION',
      'message', 'Ação inválida para o orçamento.'
    );
  END IF;

  SELECT id, quote_number, status
  INTO v_quote
  FROM public.quotes
  WHERE id = p_quote_id
    AND organization_id = p_org_id
    AND customer_id = v_cust.id
  FOR UPDATE;

  IF v_quote.id IS NULL THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'QUOTE_NOT_FOUND',
      'message', 'Orçamento não encontrado para este cliente.'
    );
  END IF;

  IF v_quote.status = 'completed' THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'QUOTE_ALREADY_COMPLETED',
      'message', 'Este orçamento já foi concluído ou faturado.'
    );
  END IF;

  IF p_decision = 'approve' THEN
    UPDATE public.quotes
    SET status = 'approved',
        approved_by = 'client',
        approved_at = NOW(),
        updated_at = NOW()
    WHERE id = v_quote.id;

    RETURN jsonb_build_object(
      'success', true,
      'status', 'approved',
      'message', 'Orçamento #' || v_quote.quote_number || ' aprovado com sucesso!'
    );
  ELSE
    UPDATE public.quotes
    SET status = 'rejected',
        approved_by = NULL,
        approved_at = NULL,
        updated_at = NOW()
    WHERE id = v_quote.id;

    RETURN jsonb_build_object(
      'success', true,
      'status', 'rejected',
      'message', 'Orçamento #' || v_quote.quote_number || ' recusado.'
    );
  END IF;
END;
$$;

GRANT EXECUTE ON FUNCTION public.public_marketplace_respond_customer_quote(UUID, UUID, TEXT, UUID, TEXT) TO anon, authenticated;

-- ============================================================================
-- 19. RPCS DE CONFIGURAÇÃO DO MERCADO PAGO POR EMPRESA (/settings/organization)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.org_get_marketplace_mp_settings(
  p_org_id UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth
AS $$
DECLARE
  v_cfg public.organization_mercadopago_settings%ROWTYPE;
  v_masked_token TEXT := '';
  v_has_token BOOLEAN := false;
  v_role public.organization_role;
BEGIN
  IF NOT public.is_org_member(p_org_id, auth.uid()) THEN
    RAISE EXCEPTION 'Acesso negado: você não pertence a esta organização.'
      USING ERRCODE = '42501';
  END IF;

  v_role := public.get_user_organization_role(p_org_id, auth.uid());
  IF v_role NOT IN ('owner', 'admin') AND NOT EXISTS (
    SELECT 1 FROM public.organization_member_dashboard_modules p
    WHERE p.organization_id = p_org_id AND p.user_id = auth.uid() AND p.module_code = 'MOD-07'
  ) THEN
    RAISE EXCEPTION 'Acesso negado: você não possui permissão para gerenciar configurações da organização.'
      USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_cfg
  FROM public.organization_mercadopago_settings
  WHERE organization_id = p_org_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object(
      'organizationId', p_org_id,
      'hasAccessToken', false,
      'maskedAccessToken', '',
      'publicKey', '',
      'hasWebhookSecret', false,
      'accountId', '',
      'accountName', '',
      'accountEmail', '',
      'isSandbox', false,
      'notificationUrl', 'https://controlesoft.vercel.app/api/mercadopago/marketplace-webhook',
      'isActive', false,
      'connectionVerified', false,
      'lastTestedAt', NULL
    );
  END IF;

  v_has_token := length(trim(COALESCE(v_cfg.access_token, ''))) > 10;
  IF v_has_token THEN
    -- Nunca expõe o Access Token completo após o cadastro
    v_masked_token := substring(v_cfg.access_token FROM 1 FOR 12)
      || '••••••••••••••••'
      || substring(v_cfg.access_token FROM GREATEST(1, length(v_cfg.access_token) - 5) FOR 6);
  END IF;

  RETURN jsonb_build_object(
    'id', v_cfg.id,
    'organizationId', v_cfg.organization_id,
    'hasAccessToken', v_has_token,
    'maskedAccessToken', v_masked_token,
    'publicKey', COALESCE(v_cfg.public_key, ''),
    'hasWebhookSecret', length(trim(COALESCE(v_cfg.webhook_secret, ''))) > 0,
    'accountId', COALESCE(v_cfg.account_id, ''),
    'accountName', COALESCE(v_cfg.account_name, ''),
    'accountEmail', COALESCE(v_cfg.account_email, ''),
    'isSandbox', v_cfg.is_sandbox,
    'notificationUrl', COALESCE(v_cfg.notification_url, 'https://controlesoft.vercel.app/api/mercadopago/marketplace-webhook'),
    'isActive', v_cfg.is_active,
    'connectionVerified', v_cfg.connection_verified,
    'lastTestedAt', v_cfg.last_tested_at,
    'updatedAt', v_cfg.updated_at
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.org_get_marketplace_mp_settings(UUID) TO authenticated;

CREATE OR REPLACE FUNCTION public.org_save_marketplace_mp_settings(
  p_org_id UUID,
  p_access_token TEXT DEFAULT NULL,
  p_public_key TEXT DEFAULT '',
  p_webhook_secret TEXT DEFAULT NULL,
  p_account_id TEXT DEFAULT '',
  p_account_name TEXT DEFAULT '',
  p_account_email TEXT DEFAULT '',
  p_is_sandbox BOOLEAN DEFAULT false,
  p_notification_url TEXT DEFAULT 'https://controlesoft.vercel.app/api/mercadopago/marketplace-webhook',
  p_is_active BOOLEAN DEFAULT true,
  p_connection_verified BOOLEAN DEFAULT false
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth
AS $$
DECLARE
  v_existing public.organization_mercadopago_settings%ROWTYPE;
  v_final_token TEXT;
  v_final_secret TEXT;
  v_role public.organization_role;
BEGIN
  IF NOT public.is_org_member(p_org_id, auth.uid()) THEN
    RAISE EXCEPTION 'Acesso negado: você não pertence a esta organização.'
      USING ERRCODE = '42501';
  END IF;

  v_role := public.get_user_organization_role(p_org_id, auth.uid());
  IF v_role NOT IN ('owner', 'admin') AND NOT EXISTS (
    SELECT 1 FROM public.organization_member_dashboard_modules p
    WHERE p.organization_id = p_org_id AND p.user_id = auth.uid() AND p.module_code = 'MOD-07'
  ) THEN
    RAISE EXCEPTION 'Acesso negado: você não possui permissão para alterar configurações do Mercado Pago desta organização.'
      USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_existing
  FROM public.organization_mercadopago_settings
  WHERE organization_id = p_org_id;

  -- Se o usuário não digitou um novo token (ou enviou máscara com •), preserva o token já salvo no banco
  IF p_access_token IS NOT NULL AND trim(p_access_token) <> '' AND position('•' IN p_access_token) = 0 THEN
    v_final_token := trim(p_access_token);
  ELSE
    v_final_token := COALESCE(v_existing.access_token, '');
  END IF;

  IF p_webhook_secret IS NOT NULL AND trim(p_webhook_secret) <> '' AND position('•' IN p_webhook_secret) = 0 THEN
    v_final_secret := trim(p_webhook_secret);
  ELSE
    v_final_secret := COALESCE(v_existing.webhook_secret, '');
  END IF;

  IF v_existing.id IS NOT NULL THEN
    UPDATE public.organization_mercadopago_settings
    SET
      access_token = v_final_token,
      public_key = trim(COALESCE(p_public_key, '')),
      webhook_secret = v_final_secret,
      account_id = COALESCE(NULLIF(trim(COALESCE(p_account_id, '')), ''), account_id),
      account_name = COALESCE(NULLIF(trim(COALESCE(p_account_name, '')), ''), account_name),
      account_email = COALESCE(NULLIF(trim(COALESCE(p_account_email, '')), ''), account_email),
      is_sandbox = COALESCE(p_is_sandbox, false),
      notification_url = COALESCE(NULLIF(trim(COALESCE(p_notification_url, '')), ''), 'https://controlesoft.vercel.app/api/mercadopago/marketplace-webhook'),
      is_active = CASE WHEN length(v_final_token) > 10 THEN COALESCE(p_is_active, true) ELSE false END,
      connection_verified = CASE
        WHEN p_connection_verified THEN true
        WHEN v_final_token IS DISTINCT FROM v_existing.access_token THEN false
        ELSE v_existing.connection_verified
      END,
      last_tested_at = CASE WHEN p_connection_verified THEN NOW() ELSE v_existing.last_tested_at END,
      updated_by = auth.uid(),
      updated_at = NOW()
    WHERE id = v_existing.id;
  ELSE
    INSERT INTO public.organization_mercadopago_settings (
      organization_id,
      access_token,
      public_key,
      webhook_secret,
      account_id,
      account_name,
      account_email,
      is_sandbox,
      notification_url,
      is_active,
      connection_verified,
      last_tested_at,
      updated_by
    ) VALUES (
      p_org_id,
      v_final_token,
      trim(COALESCE(p_public_key, '')),
      v_final_secret,
      trim(COALESCE(p_account_id, '')),
      trim(COALESCE(p_account_name, '')),
      trim(COALESCE(p_account_email, '')),
      COALESCE(p_is_sandbox, false),
      COALESCE(NULLIF(trim(COALESCE(p_notification_url, '')), ''), 'https://controlesoft.vercel.app/api/mercadopago/marketplace-webhook'),
      CASE WHEN length(v_final_token) > 10 THEN COALESCE(p_is_active, true) ELSE false END,
      COALESCE(p_connection_verified, false),
      CASE WHEN p_connection_verified THEN NOW() ELSE NULL END,
      auth.uid()
    );
  END IF;

  RETURN public.org_get_marketplace_mp_settings(p_org_id);
END;
$$;

GRANT EXECUTE ON FUNCTION public.org_save_marketplace_mp_settings(UUID, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, BOOLEAN, TEXT, BOOLEAN, BOOLEAN) TO authenticated;
