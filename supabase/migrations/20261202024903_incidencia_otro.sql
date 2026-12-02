SET LOCAL lock_timeout = '3s';
-- Amplía las causas sin modificar registros ni confirmar el contenido del motivo.
ALTER TABLE public.pedidos DROP CONSTRAINT pedidos_no_surtido_clase_check;
ALTER TABLE public.pedidos ADD CONSTRAINT pedidos_no_surtido_clase_check
  CHECK (no_surtido_clase IN ('no_surtido','cancelacion_cliente','registro_erroneo','otro'));
ALTER TABLE public.solicitudes_cobertura_items DROP CONSTRAINT solicitudes_cobertura_items_no_surtido_clase_check;
ALTER TABLE public.solicitudes_cobertura_items ADD CONSTRAINT solicitudes_cobertura_items_no_surtido_clase_check
  CHECK (no_surtido_clase IN ('no_surtido','cancelacion_cliente','registro_erroneo','otro'));
CREATE OR REPLACE FUNCTION public.registrar_incidencia_comida(
  p_tipo text, p_id bigint, p_motivo text, p_rol text, p_entregado_esperado timestamptz, p_fecha_esperada date, p_clase text, p_conciliada_esperada timestamptz
) RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path = pg_catalog, public AS $$
DECLARE r record; padre bigint; estado_padre text; fecha date; instante timestamptz := clock_timestamp();
BEGIN
  IF p_tipo NOT IN ('regular','cobertura') OR p_tipo IS NULL OR p_id IS NULL OR p_id <= 0 THEN
    RAISE EXCEPTION 'comida_invalida';
  END IF;
  IF p_rol NOT IN ('admin','gerente') OR p_rol IS NULL THEN RAISE EXCEPTION 'autor_no_autorizado'; END IF;
  IF p_clase IS NULL OR p_clase NOT IN ('no_surtido','cancelacion_cliente','registro_erroneo','otro') THEN RAISE EXCEPTION 'clase_invalida'; END IF;
  IF p_clase <> 'no_surtido' AND p_rol <> 'admin' THEN RAISE EXCEPTION 'autor_no_autorizado'; END IF;
  IF p_motivo IS NULL OR length(btrim(p_motivo)) NOT BETWEEN 5 AND 500 OR
     p_motivo ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'motivo_invalido'; END IF;
  IF p_tipo='regular' THEN
    SELECT * INTO r FROM public.pedidos WHERE id=p_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'comida_no_encontrada'; END IF;
    fecha := r.fecha_menu;
  ELSE
    SELECT solicitud_id INTO padre FROM public.solicitudes_cobertura_items WHERE id=p_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'comida_no_encontrada'; END IF;
    SELECT estado INTO estado_padre FROM public.solicitudes_cobertura WHERE id=padre FOR UPDATE;
    IF estado_padre IS NULL OR estado_padre='cancelada' THEN RAISE EXCEPTION 'solicitud_cancelada'; END IF;
    SELECT * INTO r FROM public.solicitudes_cobertura_items WHERE id=p_id AND solicitud_id=padre FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'comida_no_encontrada'; END IF;
    fecha := r.fecha_servicio;
  END IF;
  IF p_clase <> 'cancelacion_cliente' AND fecha > (instante AT TIME ZONE 'America/Mexico_City')::date THEN RAISE EXCEPTION 'servicio_futuro'; END IF;
  IF p_fecha_esperada IS NULL OR fecha IS DISTINCT FROM p_fecha_esperada THEN RAISE EXCEPTION 'fecha_servicio_actualizada'; END IF;
  -- Un doble clic o una respuesta perdida recupera la misma autorización.
  IF r.no_surtido_en IS NOT NULL THEN
    IF r.no_surtido_clase IS DISTINCT FROM p_clase OR r.no_surtido_motivo IS DISTINCT FROM btrim(p_motivo) THEN RAISE EXCEPTION 'incidencia_ya_registrada'; END IF;
    RETURN to_jsonb(r);
  END IF;
  IF r.entregado_en IS DISTINCT FROM p_entregado_esperado OR r.entrega_conciliada_en IS DISTINCT FROM p_conciliada_esperada THEN RAISE EXCEPTION 'estado_entrega_actualizado'; END IF;
  IF p_tipo='regular' THEN
    UPDATE public.pedidos SET no_surtido_clase=p_clase, no_surtido_en=instante, no_surtido_motivo=btrim(p_motivo), no_surtido_por=p_rol
      WHERE id=p_id RETURNING * INTO r;
  ELSE
    UPDATE public.solicitudes_cobertura_items SET no_surtido_clase=p_clase, no_surtido_en=instante, no_surtido_motivo=btrim(p_motivo), no_surtido_por=p_rol
      WHERE id=p_id RETURNING * INTO r;
  END IF;
  RETURN to_jsonb(r);
END;
$$;
REVOKE ALL ON FUNCTION public.registrar_incidencia_comida(text,bigint,text,text,timestamptz,date,text,timestamptz) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.registrar_incidencia_comida(text,bigint,text,text,timestamptz,date,text,timestamptz) TO service_role;
NOTIFY pgrst,'reload schema';
