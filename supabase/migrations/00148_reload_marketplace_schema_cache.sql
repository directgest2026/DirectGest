-- Garante que a RPC public_marketplace_create_checkout_order tenha permissão de execução
-- e força o PostgREST a recarregar o schema cache.
DO $$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname = 'public_marketplace_create_checkout_order'
  ) THEN
    GRANT EXECUTE ON FUNCTION public.public_marketplace_create_checkout_order(UUID, UUID, JSONB, TEXT, JSONB, TEXT) TO anon, authenticated, service_role;
  END IF;
END $$;

NOTIFY pgrst, 'reload schema';
