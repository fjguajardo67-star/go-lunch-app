-- Solo operaciones del supervisor. Las excepciones administrativas usan otra función.

CREATE OR REPLACE FUNCTION public.guardar_lote_cobertura_supervisor(
  p_supervisor_id bigint,p_fecha date,p_turno varchar,p_zona varchar,p_folio text,
  p_responsable_numero text,p_items jsonb,p_entrega_programada_en timestamptz,
  p_idempotencia uuid,p_solicitud_id bigint DEFAULT NULL,p_version timestamptz DEFAULT NULL
) RETURNS SETOF public.solicitudes_cobertura
LANGUAGE plpgsql SECURITY INVOKER SET search_path=pg_catalog,public AS $$
DECLARE
  v_ahora timestamptz;
  v_hoy date;
  v_super public.supervisores_cobertura%ROWTYPE;
  v_empleado public.empleados%ROWTYPE;
  v_responsable public.empleados%ROWTYPE;
  v_menu public.menus_cobertura%ROWTYPE;
  v_s public.solicitudes_cobertura%ROWTYPE;
  v_id bigint;
  v_items jsonb;
  v_guardados jsonb;
  v_limite timestamptz;
  v_error text;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtext('cobertura:'||p_fecha::text));
  v_ahora:=clock_timestamp(); v_hoy:=timezone('America/Mexico_City',v_ahora)::date;
  IF p_fecha IS NULL OR p_fecha<>v_hoy THEN RAISE EXCEPTION 'fecha_cobertura_invalida'; END IF;
  SELECT * INTO v_super FROM public.supervisores_cobertura WHERE id=p_supervisor_id AND activo=true
    AND vigente_desde<=p_fecha AND (vigente_hasta IS NULL OR vigente_hasta>=p_fecha);
  IF NOT FOUND THEN RAISE EXCEPTION 'supervisor_no_autorizado'; END IF;
  SELECT * INTO v_empleado FROM public.empleados WHERE telefono=v_super.empleado_telefono AND activo=true;
  IF NOT FOUND THEN RAISE EXCEPTION 'supervisor_no_autorizado'; END IF;
  IF p_turno IS NULL OR p_turno NOT IN ('turno_a','turno_b') THEN RAISE EXCEPTION 'turno_cobertura_invalido'; END IF;
  IF p_zona IS NULL OR p_zona NOT IN ('zona_vdc','zona_refris') THEN RAISE EXCEPTION 'zona_invalida'; END IF;
  IF p_idempotencia IS NULL THEN RAISE EXCEPTION 'idempotencia_cobertura_invalida'; END IF;
  IF p_items IS NULL OR jsonb_typeof(p_items)<>'array' OR jsonb_array_length(p_items)=0 THEN RAISE EXCEPTION 'sin_alimentos'; END IF;
  SELECT jsonb_agg(jsonb_build_object('numero_empleado',trim(x->>'numero_empleado'),'opcion_id',x->>'opcion_id') ORDER BY trim(x->>'numero_empleado'))
    INTO v_items FROM jsonb_array_elements(p_items) x;
  IF p_solicitud_id IS NULL THEN
    SELECT * INTO v_s FROM public.solicitudes_cobertura WHERE idempotencia=p_idempotencia FOR UPDATE;
    IF FOUND AND (v_s.supervisor_id IS DISTINCT FROM p_supervisor_id OR v_s.origen<>'supervisor') THEN
      RAISE EXCEPTION 'idempotencia_cobertura_invalida';
    END IF;
  ELSE
    SELECT * INTO v_s FROM public.solicitudes_cobertura
      WHERE id=p_solicitud_id AND supervisor_id=p_supervisor_id AND origen='supervisor' FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'solicitud_cobertura_no_encontrada'; END IF;
  END IF;
  IF v_s.id IS NOT NULL THEN
    IF v_s.fecha_servicio<>p_fecha THEN RAISE EXCEPTION 'fecha_cobertura_invalida'; END IF;
    SELECT jsonb_agg(jsonb_build_object('numero_empleado',empleado_numero_snapshot,'opcion_id',opcion_id) ORDER BY empleado_numero_snapshot)
      INTO v_guardados FROM public.solicitudes_cobertura_items WHERE solicitud_id=v_s.id;
    -- Un reintento tras perder la respuesta recupera el mismo folio, incluso
    -- si el reloj ya cruzó el límite; jamás vuelve a insertar ni cambia datos.
    IF v_s.estado<>'cancelada' AND v_s.turno=p_turno AND v_s.zona=p_zona
      AND v_s.entrega_programada_en IS NOT DISTINCT FROM p_entrega_programada_en
      AND v_s.responsable_numero_snapshot=trim(p_responsable_numero) AND v_guardados=v_items THEN
      RETURN NEXT v_s; RETURN;
    END IF;
    IF p_solicitud_id IS NULL THEN RAISE EXCEPTION 'idempotencia_cobertura_invalida'; END IF;
    -- Serializa también contra el escaneo de las etiquetas del mismo folio.
    PERFORM id FROM public.solicitudes_cobertura_items WHERE solicitud_id=v_s.id FOR UPDATE;
    IF v_s.estado<>'confirmada' OR EXISTS(SELECT 1 FROM public.solicitudes_cobertura_items WHERE solicitud_id=v_s.id AND entregado_en IS NOT NULL) THEN
      RAISE EXCEPTION 'solicitud_ya_entregada';
    END IF;
    IF v_s.actualizado_en IS DISTINCT FROM p_version THEN RAISE EXCEPTION 'version_cobertura_desactualizada'; END IF;
    v_limite:=coalesce(v_s.entrega_programada_en,
      (p_fecha+CASE WHEN v_s.turno='turno_a' THEN time '10:00' WHEN v_s.zona='zona_vdc' THEN time '18:00' ELSE time '17:00' END) AT TIME ZONE 'America/Mexico_City');
    IF v_limite<v_ahora+interval '2 hours' THEN RAISE EXCEPTION 'anticipacion_cobertura_insuficiente'; END IF;
  END IF;
  IF p_entrega_programada_en IS NULL OR p_entrega_programada_en<v_ahora+interval '2 hours'
    OR timezone('America/Mexico_City',p_entrega_programada_en)::date<>p_fecha THEN
    RAISE EXCEPTION 'anticipacion_cobertura_insuficiente';
  END IF;
  SELECT * INTO v_menu FROM public.menus_cobertura WHERE fecha=p_fecha AND activo=true;
  IF NOT FOUND THEN RAISE EXCEPTION 'menu_cobertura_no_disponible'; END IF;
  -- En altas p_version es la versión del menú; en edición es la del folio.
  IF v_s.id IS NULL THEN
    IF p_version IS NULL OR p_version IS DISTINCT FROM v_menu.actualizado_en THEN
      RAISE EXCEPTION 'menu_cobertura_desactualizado';
    END IF;
  ELSE
    v_menu.opcion_1:=v_s.menu_snapshot->>'opcion_1';
    v_menu.opcion_2:=v_s.menu_snapshot->>'opcion_2';
    v_menu.opcion_3:=v_s.menu_snapshot->>'opcion_3';
  END IF;
  SELECT * INTO v_responsable FROM public.empleados WHERE numero_empleado=trim(p_responsable_numero) AND activo=true;
  IF NOT FOUND THEN RAISE EXCEPTION 'responsable_no_encontrado'; END IF;
  IF EXISTS(SELECT 1 FROM jsonb_array_elements(p_items) x WHERE x->>'opcion_id' IS NULL OR x->>'opcion_id' NOT IN ('especial_1','especial_2','especial_3')) THEN
    RAISE EXCEPTION 'opcion_especial_invalida';
  END IF;
  SELECT string_agg(numero,', ') INTO v_error FROM (
    SELECT trim(x->>'numero_empleado') AS numero FROM jsonb_array_elements(p_items) x
    GROUP BY trim(x->>'numero_empleado') HAVING count(*)>1) r;
  IF v_error IS NOT NULL THEN RAISE EXCEPTION 'empleados_repetidos:%',v_error; END IF;
  SELECT string_agg(coalesce(x->>'numero_empleado','(sin número)'),', ') INTO v_error
    FROM jsonb_array_elements(p_items) x LEFT JOIN public.empleados e ON e.numero_empleado=trim(x->>'numero_empleado') AND e.activo=true
    WHERE e.telefono IS NULL;
  IF v_error IS NOT NULL THEN RAISE EXCEPTION 'empleados_no_encontrados:%',v_error; END IF;
  SELECT string_agg(e.numero_empleado,', ') INTO v_error FROM jsonb_array_elements(p_items) x
    JOIN public.empleados e ON e.numero_empleado=trim(x->>'numero_empleado')
    JOIN public.solicitudes_cobertura_items i ON i.empleado_telefono=e.telefono AND i.fecha_servicio=p_fecha
    JOIN public.solicitudes_cobertura s ON s.id=i.solicitud_id
    WHERE s.turno=p_turno AND s.estado<>'cancelada' AND (v_s.id IS NULL OR s.id<>v_s.id);
  IF v_error IS NOT NULL THEN RAISE EXCEPTION 'empleados_ya_asignados:%',v_error; END IF;
  -- Volver a leer el reloj tras los bloqueos. Rige el primer corte entre ambos turnos.
  v_ahora := clock_timestamp();
  IF v_ahora >= ((v_hoy + CASE WHEN p_turno='turno_a' OR v_s.turno='turno_a' THEN time '07:00' ELSE time '14:00' END)
                 AT TIME ZONE 'America/Mexico_City') THEN
    RAISE EXCEPTION 'cobertura_cerrada';
  END IF;
  IF v_s.id IS NULL THEN
    INSERT INTO public.solicitudes_cobertura(folio,fecha_servicio,supervisor_id,supervisor_numero_snapshot,supervisor_nombre_snapshot,
      responsable_telefono,responsable_numero_snapshot,responsable_nombre_snapshot,zona,turno,estado,entrega_programada_en,idempotencia,total_porciones)
    VALUES(p_folio,p_fecha,p_supervisor_id,v_empleado.numero_empleado,v_empleado.nombre,
      v_responsable.telefono,v_responsable.numero_empleado,v_responsable.nombre,p_zona,p_turno,'confirmada',p_entrega_programada_en,p_idempotencia,jsonb_array_length(p_items))
    RETURNING id INTO v_id;
  ELSE
    v_id:=v_s.id;
    UPDATE public.solicitudes_cobertura SET responsable_telefono=v_responsable.telefono,
      responsable_numero_snapshot=v_responsable.numero_empleado,responsable_nombre_snapshot=v_responsable.nombre,
      zona=p_zona,turno=p_turno,entrega_programada_en=p_entrega_programada_en,idempotencia=coalesce(idempotencia,p_idempotencia),
      total_porciones=jsonb_array_length(p_items),actualizado_en=clock_timestamp() WHERE id=v_id;
    DELETE FROM public.solicitudes_cobertura_items i WHERE i.solicitud_id=v_id AND NOT EXISTS(
      SELECT 1 FROM jsonb_array_elements(p_items) x WHERE trim(x->>'numero_empleado')=i.empleado_numero_snapshot);
  END IF;
  INSERT INTO public.solicitudes_cobertura_items(solicitud_id,fecha_servicio,empleado_telefono,empleado_numero_snapshot,empleado_nombre_snapshot,opcion_id,opcion_texto)
    SELECT v_id,p_fecha,e.telefono,e.numero_empleado,e.nombre,x->>'opcion_id',
      CASE x->>'opcion_id' WHEN 'especial_1' THEN v_menu.opcion_1 WHEN 'especial_2' THEN v_menu.opcion_2 ELSE v_menu.opcion_3 END
    FROM jsonb_array_elements(p_items) x JOIN public.empleados e ON e.numero_empleado=trim(x->>'numero_empleado') AND e.activo=true
    ON CONFLICT(solicitud_id,empleado_telefono) DO UPDATE SET opcion_id=excluded.opcion_id,opcion_texto=excluded.opcion_texto;
  RETURN QUERY SELECT * FROM public.solicitudes_cobertura WHERE id=v_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.cancelar_lote_cobertura_supervisor(p_supervisor_id bigint,p_solicitud_id bigint,p_version timestamptz)
RETURNS SETOF public.solicitudes_cobertura LANGUAGE plpgsql SECURITY INVOKER SET search_path=pg_catalog,public AS $$
DECLARE v_s public.solicitudes_cobertura%ROWTYPE; v_hoy date; v_ahora timestamptz; v_entrega timestamptz;
BEGIN
  v_hoy:=timezone('America/Mexico_City',clock_timestamp())::date;
  PERFORM pg_advisory_xact_lock(hashtext('cobertura:'||v_hoy::text)); v_ahora:=clock_timestamp();
  IF NOT EXISTS(SELECT 1 FROM public.supervisores_cobertura s JOIN public.empleados e ON e.telefono=s.empleado_telefono
    WHERE s.id=p_supervisor_id AND s.activo=true AND e.activo=true AND s.vigente_desde<=v_hoy AND (s.vigente_hasta IS NULL OR s.vigente_hasta>=v_hoy)) THEN
    RAISE EXCEPTION 'supervisor_no_autorizado';
  END IF;
  SELECT * INTO v_s FROM public.solicitudes_cobertura WHERE id=p_solicitud_id AND supervisor_id=p_supervisor_id AND origen='supervisor' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'solicitud_cobertura_no_encontrada'; END IF;
  IF v_s.estado='cancelada' THEN RETURN NEXT v_s; RETURN; END IF;
  IF v_s.fecha_servicio<>v_hoy THEN RAISE EXCEPTION 'fecha_cobertura_invalida'; END IF;
  PERFORM id FROM public.solicitudes_cobertura_items WHERE solicitud_id=v_s.id FOR UPDATE;
  IF v_s.estado<>'confirmada' OR EXISTS(SELECT 1 FROM public.solicitudes_cobertura_items WHERE solicitud_id=v_s.id AND entregado_en IS NOT NULL) THEN RAISE EXCEPTION 'solicitud_ya_entregada'; END IF;
  IF v_s.actualizado_en IS DISTINCT FROM p_version THEN RAISE EXCEPTION 'version_cobertura_desactualizada'; END IF;
  v_entrega:=coalesce(v_s.entrega_programada_en,
    (v_hoy+CASE WHEN v_s.turno='turno_a' THEN time '10:00' WHEN v_s.zona='zona_vdc' THEN time '18:00' ELSE time '17:00' END) AT TIME ZONE 'America/Mexico_City');
  IF v_entrega<v_ahora+interval '2 hours' THEN RAISE EXCEPTION 'anticipacion_cobertura_insuficiente'; END IF;
  -- Volver a leer el reloj tras los bloqueos. Rige el primer corte entre ambos turnos.
  v_ahora := clock_timestamp();
  IF v_ahora >= ((v_hoy + CASE WHEN v_s.turno='turno_a' THEN time '07:00' ELSE time '14:00' END)
                 AT TIME ZONE 'America/Mexico_City') THEN
    RAISE EXCEPTION 'cobertura_cerrada';
  END IF;
  RETURN QUERY UPDATE public.solicitudes_cobertura SET estado='cancelada',cancelado_en=v_ahora,actualizado_en=v_ahora WHERE id=v_s.id RETURNING *;
END;
$$;

REVOKE ALL ON FUNCTION public.guardar_lote_cobertura_supervisor(bigint,date,varchar,varchar,text,text,jsonb,timestamptz,uuid,bigint,timestamptz) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.guardar_lote_cobertura_supervisor(bigint,date,varchar,varchar,text,text,jsonb,timestamptz,uuid,bigint,timestamptz) TO service_role;
REVOKE ALL ON FUNCTION public.cancelar_lote_cobertura_supervisor(bigint,bigint,timestamptz) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.cancelar_lote_cobertura_supervisor(bigint,bigint,timestamptz) TO service_role;
