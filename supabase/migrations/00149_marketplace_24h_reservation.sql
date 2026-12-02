-- Atualiza o prazo de reserva de estoque do Marketplace para 1 dia (24 horas) no checkout PIX,
-- mantendo o retorno automático ao estoque caso o pagamento não seja confirmado até o dia seguinte.
DO $$
DECLARE
  v_def TEXT;
  v_updated TEXT;
BEGIN
  SELECT pg_get_functiondef(p.oid)
  INTO v_def
  FROM pg_proc p
  JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public'
    AND p.proname = 'public_marketplace_create_checkout_order'
  LIMIT 1;

  IF v_def IS NOT NULL THEN
    v_updated := replace(v_def, 'INTERVAL ''30 minutes''', 'INTERVAL ''1 day''');
    EXECUTE v_updated;
  END IF;
END $$;

NOTIFY pgrst, 'reload schema';
