-- =============================================================================
-- MIGRATION: 00147_marketplace_store_customization.sql
-- DESCRIÇÃO:
--   1. Adiciona coluna marketplace_customization (JSONB) e garante logo_url na
--      tabela public.organizations para armazenar a identidade visual e textos
--      da loja virtual pública (/marketplace) de cada empresa.
--   2. Atualiza a RPC public.public_marketplace_get_store_info para retornar
--      logoUrl e customization da empresa para os visitantes da loja.
--   3. Cria as RPCs public.org_get_marketplace_customization e
--      public.org_save_marketplace_customization para leitura e gravação
--      na tela /settings/organization.
-- =============================================================================

BEGIN;

-- 1. Garantir colunas logo_url e marketplace_customization em public.organizations
ALTER TABLE public.organizations
  ADD COLUMN IF NOT EXISTS logo_url TEXT,
  ADD COLUMN IF NOT EXISTS marketplace_customization JSONB NOT NULL DEFAULT '{}'::jsonb;

-- 2. Atualizar RPC pública public_marketplace_get_store_info para retornar customização da empresa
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
  v_mp RECORD;
  v_online_enabled BOOLEAN := FALSE;
  v_public_key TEXT := '';
  v_customization JSONB := '{}'::jsonb;
  v_effective_logo TEXT := NULL;
BEGIN
  IF p_org_id IS NOT NULL THEN
    SELECT id, name, slug, logo_url, pdv_background_url, marketplace_customization
    INTO v_org
    FROM public.organizations
    WHERE id = p_org_id
      AND is_active = TRUE
    LIMIT 1;
  ELSIF p_slug IS NOT NULL AND btrim(p_slug) <> '' THEN
    SELECT id, name, slug, logo_url, pdv_background_url, marketplace_customization
    INTO v_org
    FROM public.organizations
    WHERE slug = btrim(p_slug)
      AND is_active = TRUE
    LIMIT 1;
  ELSE
    SELECT id, name, slug, logo_url, pdv_background_url, marketplace_customization
    INTO v_org
    FROM public.organizations
    WHERE is_active = TRUE
    ORDER BY created_at ASC
    LIMIT 1;
  END IF;

  IF v_org.id IS NULL THEN
    RETURN jsonb_build_object(
      'success', FALSE,
      'error', 'STORE_NOT_FOUND',
      'message', 'Loja não encontrada ou inativa.'
    );
  END IF;

  SELECT is_active, public_key, access_token
  INTO v_mp
  FROM public.organization_mercadopago_settings
  WHERE organization_id = v_org.id;

  IF v_mp IS NOT NULL AND v_mp.is_active = TRUE AND COALESCE(btrim(v_mp.access_token), '') <> '' THEN
    v_online_enabled := TRUE;
    v_public_key := COALESCE(v_mp.public_key, '');
  END IF;

  v_customization := COALESCE(v_org.marketplace_customization, '{}'::jsonb);
  v_effective_logo := COALESCE(
    NULLIF(btrim(v_customization->>'logoUrl'), ''),
    NULLIF(btrim(v_org.logo_url), ''),
    NULLIF(btrim(v_org.pdv_background_url), '')
  );

  RETURN jsonb_build_object(
    'success', TRUE,
    'organization', jsonb_build_object(
      'id', v_org.id,
      'name', v_org.name,
      'slug', v_org.slug,
      'logoUrl', v_effective_logo,
      'onlinePaymentEnabled', v_online_enabled,
      'mercadoPagoPublicKey', v_public_key,
      'customization', v_customization || jsonb_build_object('logoUrl', v_effective_logo)
    )
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.public_marketplace_get_store_info(UUID, TEXT) TO anon, authenticated;

-- 3. RPC para obter a customização do Marketplace da organização
CREATE OR REPLACE FUNCTION public.org_get_marketplace_customization(
  p_org_id UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_org RECORD;
  v_customization JSONB;
  v_effective_logo TEXT;
BEGIN
  IF p_org_id IS NULL THEN
    RETURN jsonb_build_object('success', FALSE, 'message', 'Organização não informada.');
  END IF;

  SELECT id, name, slug, logo_url, pdv_background_url, marketplace_customization
  INTO v_org
  FROM public.organizations
  WHERE id = p_org_id
  LIMIT 1;

  IF v_org.id IS NULL THEN
    RETURN jsonb_build_object('success', FALSE, 'message', 'Empresa não encontrada.');
  END IF;

  v_customization := COALESCE(v_org.marketplace_customization, '{}'::jsonb);
  v_effective_logo := COALESCE(
    NULLIF(btrim(v_customization->>'logoUrl'), ''),
    NULLIF(btrim(v_org.logo_url), ''),
    NULLIF(btrim(v_org.pdv_background_url), '')
  );

  RETURN jsonb_build_object(
    'success', TRUE,
    'logoUrl', v_effective_logo,
    'customization', v_customization || jsonb_build_object('logoUrl', v_effective_logo)
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.org_get_marketplace_customization(UUID) TO authenticated;

-- 4. RPC para salvar a customização do Marketplace da organização
CREATE OR REPLACE FUNCTION public.org_save_marketplace_customization(
  p_org_id UUID,
  p_customization JSONB,
  p_logo_url TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id UUID := auth.uid();
  v_has_permission BOOLEAN := FALSE;
  v_clean_customization JSONB := COALESCE(p_customization, '{}'::jsonb);
  v_logo TEXT;
BEGIN
  IF v_user_id IS NULL THEN
    RETURN jsonb_build_object('success', FALSE, 'message', 'Usuário não autenticado.');
  END IF;

  SELECT EXISTS (
    SELECT 1
    FROM public.organization_members om
    WHERE om.organization_id = p_org_id
      AND om.user_id = v_user_id
      AND COALESCE(om.is_active, TRUE) = TRUE
      AND (
        om.role IN ('owner', 'admin')
        OR 'MOD-07' = ANY(COALESCE(om.allowed_modules, ARRAY[]::TEXT[]))
        OR 'MOD-13' = ANY(COALESCE(om.allowed_modules, ARRAY[]::TEXT[]))
      )
  ) INTO v_has_permission;

  IF NOT v_has_permission THEN
    RETURN jsonb_build_object(
      'success', FALSE,
      'message', 'Você não possui permissão para alterar a customização do Marketplace desta empresa.'
    );
  END IF;

  v_logo := COALESCE(
    NULLIF(btrim(p_logo_url), ''),
    NULLIF(btrim(v_clean_customization->>'logoUrl'), '')
  );

  UPDATE public.organizations
  SET
    marketplace_customization = v_clean_customization,
    logo_url = COALESCE(v_logo, logo_url),
    updated_at = NOW()
  WHERE id = p_org_id;

  RETURN jsonb_build_object(
    'success', TRUE,
    'message', 'Customização do Marketplace salva com sucesso.',
    'customization', v_clean_customization
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.org_save_marketplace_customization(UUID, JSONB, TEXT) TO authenticated;

COMMIT;
