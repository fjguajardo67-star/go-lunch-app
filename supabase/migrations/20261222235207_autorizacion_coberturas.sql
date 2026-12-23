-- Aplicar después del corte v112. Las solicitudes no son pedidos de cocina.
CREATE TABLE public.glovis_bandeja (
  fecha date NOT NULL,
  telefono varchar NOT NULL REFERENCES public.empleados(telefono) ON UPDATE CASCADE,
  zona text NOT NULL CHECK (zona IN ('zona_vdc','zona_refris')),
  opcion text NOT NULL CHECK (opcion IN ('especial_1','especial_2','especial_3')),
  platillo text NOT NULL,
  menu_version timestamptz NOT NULL,
  revision uuid NOT NULL UNIQUE DEFAULT gen_random_uuid(),
  estado text NOT NULL DEFAULT 'pendiente' CHECK (estado IN ('pendiente','aprobada','rechazada')),
  supervisor_id bigint REFERENCES public.supervisores_cobertura(id),
  folio_id bigint REFERENCES public.solicitudes_cobertura(id),
  registrado_en timestamptz NOT NULL DEFAULT clock_timestamp(),
  resuelto_en timestamptz,
  PRIMARY KEY(fecha,telefono)
);
ALTER TABLE public.glovis_bandeja ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.glovis_bandeja FROM PUBLIC,anon,authenticated;
GRANT SELECT,INSERT,UPDATE ON public.glovis_bandeja TO service_role;
CREATE INDEX glovis_bandeja_folio ON public.glovis_bandeja(folio_id);

-- Incluye extraordinarias y revalidación de filas conservadas al editar un lote.
CREATE FUNCTION public.glovis_validar_cobertura() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog,public AS $$
DECLARE s public.solicitudes_cobertura%ROWTYPE;
BEGIN
  SELECT * INTO STRICT s FROM public.solicitudes_cobertura WHERE id=NEW.solicitud_id;
  IF s.origen='supervisor' AND s.supervisor_numero_snapshot='10129'
     AND NEW.empleado_numero_snapshot='10129' AND EXISTS (
       SELECT FROM public.supervisores_cobertura a JOIN public.empleados e ON e.telefono=a.empleado_telefono
       WHERE a.id=s.supervisor_id AND a.activo AND e.activo AND e.numero_empleado='10129'
         AND e.telefono=NEW.empleado_telefono AND a.vigente_desde<=s.fecha_servicio
         AND (a.vigente_hasta IS NULL OR a.vigente_hasta>=s.fecha_servicio)
     ) THEN RETURN NEW; END IF;
  IF EXISTS (SELECT FROM public.pedidos WHERE fecha_menu=s.fecha_servicio
      AND empleado_telefono=NEW.empleado_telefono AND turno=s.turno) THEN
    RAISE EXCEPTION 'regular_mismo_turno:%',NEW.empleado_numero_snapshot;
  END IF;
  IF s.turno='turno_b' AND EXISTS (SELECT FROM public.glovis_bandeja b
    WHERE b.fecha=s.fecha_servicio AND b.telefono=NEW.empleado_telefono AND b.estado='pendiente'
    AND clock_timestamp() < (b.fecha+time '14:00') AT TIME ZONE 'America/Mexico_City') THEN
    RAISE EXCEPTION 'requiere_autorizacion:%',NEW.empleado_numero_snapshot;
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.glovis_validar_cobertura() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER glovis_validar_cobertura BEFORE INSERT OR UPDATE OF empleado_telefono,solicitud_id,opcion_id
ON public.solicitudes_cobertura_items FOR EACH ROW EXECUTE FUNCTION public.glovis_validar_cobertura();

CREATE FUNCTION public.glovis_cobertura_b(p_accion text,p_datos jsonb,p_supervisor_id bigint)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path=pg_catalog,public AS $$
DECLARE
  dia date := timezone('America/Mexico_City',clock_timestamp())::date;
  ahora timestamptz;
  limite timestamptz := (dia+time '14:00') AT TIME ZONE 'America/Mexico_City';
  cierre timestamptz := (dia+time '13:30') AT TIME ZONE 'America/Mexico_City';
  m public.menus_cobertura%ROWTYPE;
  e public.empleados%ROWTYPE;
  b public.glovis_bandeja%ROWTYPE;
  area text := p_datos->>'zona';
  opcion_id text := p_datos->>'opcion';
  plato text;
  lista jsonb;
  lote public.solicitudes_cobertura%ROWTYPE;
  regular boolean;
  asignado boolean;
  seleccion jsonb := p_datos->'revisiones';
BEGIN
  PERFORM pg_advisory_xact_lock(hashtext('cobertura:'||dia::text));
  ahora:=clock_timestamp();
  IF timezone('America/Mexico_City',ahora)::date<>dia THEN RAISE EXCEPTION 'fecha_cobertura_invalida'; END IF;
  SELECT * INTO m FROM public.menus_cobertura WHERE fecha=dia AND activo FOR SHARE;
  IF p_accion IN ('consultar','solicitar') THEN
    SELECT * INTO e FROM public.empleados WHERE activo AND numero_empleado=p_datos->>'numero_empleado'
      AND numero_empleado ~ '^[0-9]+$';
    IF NOT FOUND THEN RAISE EXCEPTION 'empleado_inactivo'; END IF;
    SELECT * INTO b FROM public.glovis_bandeja WHERE fecha=dia AND telefono=e.telefono;
    regular:=EXISTS(SELECT FROM public.pedidos WHERE fecha_menu=dia AND empleado_telefono=e.telefono AND turno='turno_b');
    asignado:=EXISTS(SELECT FROM public.solicitudes_cobertura_items i JOIN public.solicitudes_cobertura s ON s.id=i.solicitud_id
      WHERE i.fecha_servicio=dia AND i.empleado_telefono=e.telefono AND s.turno='turno_b' AND s.estado<>'cancelada');
    IF p_accion='solicitar' THEN
      IF clock_timestamp()>=cierre THEN RAISE EXCEPTION 'cobertura_cerrada'; END IF;
      IF regular THEN RAISE EXCEPTION 'regular_mismo_turno:%',e.numero_empleado; END IF;
      IF asignado THEN RAISE EXCEPTION 'empleados_ya_asignados:%',e.numero_empleado; END IF;
      IF b.estado<>'pendiente' OR b.revision::text IS DISTINCT FROM p_datos->>'revision' THEN RAISE EXCEPTION 'bandeja_cambio'; END IF;
      IF m.fecha IS NULL OR m.actualizado_en IS DISTINCT FROM (p_datos->>'menu_version')::timestamptz THEN RAISE EXCEPTION 'menu_cobertura_desactualizado'; END IF;
      plato:=CASE opcion_id WHEN 'especial_1' THEN m.opcion_1 WHEN 'especial_2' THEN m.opcion_2 WHEN 'especial_3' THEN m.opcion_3 END;
      IF nullif(trim(plato),'') IS NULL OR coalesce(area,'') NOT IN ('zona_vdc','zona_refris') THEN RAISE EXCEPTION 'opcion_especial_invalida'; END IF;
      INSERT INTO public.glovis_bandeja(fecha,telefono,zona,opcion,platillo,menu_version)
        VALUES(dia,e.telefono,area,opcion_id,plato,m.actualizado_en)
        ON CONFLICT(fecha,telefono) DO UPDATE SET zona=excluded.zona,opcion=excluded.opcion,platillo=excluded.platillo,
          menu_version=excluded.menu_version,revision=gen_random_uuid(),registrado_en=clock_timestamp()
        RETURNING * INTO b;
    END IF;
    RETURN jsonb_build_object('fecha',dia,'nombre',e.nombre,'menu',jsonb_build_array(m.opcion_1,m.opcion_2,m.opcion_3),
      'menu_version',m.actualizado_en,'revision',b.revision,'zona',b.zona,'opcion',b.opcion,'platillo',b.platillo,
      'editable',ahora<cierre AND m.fecha IS NOT NULL AND NOT regular AND NOT asignado AND coalesce(b.estado,'pendiente')='pendiente',
      'estado',CASE WHEN asignado THEN 'Confirmada en cocina' WHEN b.estado='aprobada' THEN 'Cancelada'
        WHEN regular THEN 'Ya tienes un pedido regular en turno B' WHEN b.estado='rechazada' THEN 'Rechazada'
        WHEN b.estado='pendiente' AND ahora>=limite THEN 'Vencida sin autorización'
        WHEN b.menu_version IS DISTINCT FROM m.actualizado_en AND b.estado='pendiente' THEN 'Menú modificado. Revisa tu selección'
        WHEN b.estado='pendiente' THEN 'Pendiente de autorización' WHEN ahora>=cierre THEN 'Solicitudes cerradas'
        WHEN m.fecha IS NULL THEN 'Menú aún no disponible' ELSE 'Sin solicitud' END);
  END IF;

  IF NOT EXISTS(SELECT FROM public.supervisores_cobertura a JOIN public.empleados u ON u.telefono=a.empleado_telefono
    WHERE a.id=p_supervisor_id AND a.activo AND u.activo AND u.numero_empleado='10129'
      AND a.vigente_desde<=dia AND (a.vigente_hasta IS NULL OR a.vigente_hasta>=dia)) THEN
    RAISE EXCEPTION 'supervisor_no_autorizado';
  END IF;
  IF p_accion='bandeja' THEN
    SELECT jsonb_agg(jsonb_build_object('revision',q.revision,'zona',q.zona,'platillo',q.platillo,
      'numero',u.numero_empleado,'nombre',u.nombre,'problema',CASE WHEN NOT u.activo THEN 'Inactivo'
        WHEN r.id IS NOT NULL THEN 'Pedido regular' WHEN q.menu_version IS DISTINCT FROM m.actualizado_en THEN 'Menú modificado' END)
      ORDER BY q.zona,q.platillo,u.nombre) INTO lista
      FROM public.glovis_bandeja q JOIN public.empleados u ON u.telefono=q.telefono
      LEFT JOIN public.pedidos r ON r.empleado_telefono=q.telefono AND r.fecha_menu=dia AND r.turno='turno_b'
      WHERE q.fecha=dia AND q.estado='pendiente';
    RETURN jsonb_build_object('cerrada',ahora>=limite,'filas',coalesce(lista,'[]'::jsonb),
      'folios',(SELECT jsonb_agg(DISTINCT folio_id) FROM public.glovis_bandeja WHERE fecha=dia AND folio_id IS NOT NULL));
  END IF;
  IF ahora>=limite THEN RAISE EXCEPTION 'cobertura_cerrada'; END IF;
  IF p_accion NOT IN ('aprobar','rechazar') OR p_accion IS NULL OR coalesce(jsonb_array_length(seleccion),0)=0 THEN RAISE EXCEPTION 'sin_alimentos'; END IF;
  SELECT jsonb_agg(jsonb_build_object('numero_empleado',u.numero_empleado,'opcion_id',q.opcion)) INTO lista
    FROM public.glovis_bandeja q JOIN public.empleados u ON u.telefono=q.telefono
    WHERE q.fecha=dia AND q.zona=area AND q.estado='pendiente' AND seleccion ? q.revision::text
      AND (p_accion='rechazar' OR (u.activo AND q.menu_version=m.actualizado_en));
  IF jsonb_array_length(lista) IS DISTINCT FROM jsonb_array_length(seleccion) THEN RAISE EXCEPTION 'bandeja_cambio'; END IF;
  UPDATE public.glovis_bandeja SET estado=CASE WHEN p_accion='aprobar' THEN 'aprobada' ELSE 'rechazada' END,
    supervisor_id=p_supervisor_id,resuelto_en=clock_timestamp()
    WHERE fecha=dia AND zona=area AND estado='pendiente' AND seleccion ? revision::text;
  IF p_accion='aprobar' THEN
    IF EXISTS (SELECT FROM public.glovis_bandeja q JOIN public.pedidos r
        ON r.empleado_telefono=q.telefono AND r.fecha_menu=q.fecha AND r.turno='turno_b'
        WHERE q.fecha=dia AND seleccion ? q.revision::text) THEN
      RAISE EXCEPTION 'bandeja_cambio';
    END IF;
    SELECT * INTO STRICT lote FROM public.guardar_lote_cobertura_supervisor(p_supervisor_id,dia,'turno_b',area::varchar,
      'CE-'||to_char(dia,'YYYYMMDD')||'-'||upper(left(gen_random_uuid()::text,8)),'10129',lista,
      (dia+CASE WHEN area='zona_vdc' THEN time '18:00' ELSE time '17:30' END) AT TIME ZONE 'America/Mexico_City',
      gen_random_uuid(),NULL,m.actualizado_en);
    UPDATE public.glovis_bandeja SET folio_id=lote.id WHERE fecha=dia AND seleccion ? revision::text;
  END IF;
  RETURN jsonb_build_object('folio',lote.folio,'total',jsonb_array_length(lista));
END;
$$;
REVOKE ALL ON FUNCTION public.glovis_cobertura_b(text,jsonb,bigint) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.glovis_cobertura_b(text,jsonb,bigint) TO service_role;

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
    IF EXISTS(SELECT FROM public.glovis_bandeja WHERE folio_id=v_s.id) THEN RAISE EXCEPTION 'folio_bandeja'; END IF;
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
    WHERE s.turno=p_turno AND NOT (e.numero_empleado='10129' AND v_empleado.numero_empleado='10129') AND s.estado<>'cancelada' AND (v_s.id IS NULL OR s.id<>v_s.id);
  IF v_error IS NOT NULL THEN RAISE EXCEPTION 'empleados_ya_asignados:%',v_error; END IF;
  SELECT string_agg(e.numero_empleado,', ') INTO v_error
    FROM jsonb_array_elements(p_items) x
    JOIN public.empleados e ON e.numero_empleado=trim(x->>'numero_empleado')
    JOIN public.pedidos r ON r.empleado_telefono=e.telefono AND r.fecha_menu=p_fecha AND r.turno=p_turno
    WHERE NOT (e.numero_empleado='10129' AND v_empleado.numero_empleado='10129');
  IF v_error IS NOT NULL THEN RAISE EXCEPTION 'regular_mismo_turno:%',v_error; END IF;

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

CREATE OR REPLACE FUNCTION public.autorizar_cobertura_extraordinaria(
  p_fecha date, p_turno varchar, p_zona varchar, p_folio text,
  p_responsable_numero text, p_items jsonb, p_autorizado_por varchar,
  p_motivo text, p_entrega_programada_en timestamptz, p_idempotencia uuid, p_menu_version timestamptz DEFAULT NULL
)
RETURNS SETOF public.solicitudes_cobertura
LANGUAGE plpgsql SECURITY INVOKER SET search_path = pg_catalog, public AS $$
DECLARE
  v_ahora timestamptz := clock_timestamp();
  v_hoy date := timezone('America/Mexico_City',v_ahora)::date;
  v_menu public.menus_cobertura%ROWTYPE;
  v_responsable public.empleados%ROWTYPE;
  v_existente public.solicitudes_cobertura%ROWTYPE;
  v_id bigint;
  v_error text;
  v_items jsonb;
  v_guardados jsonb;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtext('cobertura:' || p_fecha::text));
  IF p_fecha IS NULL OR p_fecha <> v_hoy THEN RAISE EXCEPTION 'fecha_cobertura_invalida'; END IF;
  IF p_autorizado_por IS NULL OR p_autorizado_por NOT IN ('admin','gerente') THEN
    RAISE EXCEPTION 'autorizacion_extraordinaria_invalida';
  END IF;
  IF p_turno IS NULL OR p_turno NOT IN ('turno_a','turno_b') THEN RAISE EXCEPTION 'turno_cobertura_invalido'; END IF;
  IF p_zona IS NULL OR p_zona NOT IN ('zona_vdc','zona_refris') THEN RAISE EXCEPTION 'zona_invalida'; END IF;
  IF p_motivo IS NULL OR length(trim(p_motivo)) NOT BETWEEN 5 AND 500 THEN
    RAISE EXCEPTION 'motivo_extraordinario_invalido';
  END IF;
  IF p_idempotencia IS NULL THEN RAISE EXCEPTION 'idempotencia_extraordinaria_invalida'; END IF;
  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'sin_alimentos';
  END IF;
  SELECT jsonb_agg(jsonb_build_object('numero_empleado',trim(x->>'numero_empleado'),'opcion_id',x->>'opcion_id') ORDER BY trim(x->>'numero_empleado'))
    INTO v_items FROM jsonb_array_elements(p_items) x;
  -- Reintentar una confirmación cuya respuesta se perdió devuelve el mismo folio.
  SELECT * INTO v_existente FROM public.solicitudes_cobertura WHERE idempotencia = p_idempotencia;
  IF FOUND THEN
    SELECT jsonb_agg(jsonb_build_object('numero_empleado',empleado_numero_snapshot,'opcion_id',opcion_id) ORDER BY empleado_numero_snapshot)
      INTO v_guardados FROM public.solicitudes_cobertura_items WHERE solicitud_id = v_existente.id;
    IF v_existente.fecha_servicio IS DISTINCT FROM p_fecha OR v_existente.turno IS DISTINCT FROM p_turno
      OR v_existente.zona IS DISTINCT FROM p_zona OR v_existente.autorizado_por IS DISTINCT FROM p_autorizado_por
      OR v_existente.motivo_autorizacion IS DISTINCT FROM trim(p_motivo)
      OR v_existente.entrega_programada_en IS DISTINCT FROM p_entrega_programada_en
      OR v_existente.responsable_numero_snapshot IS DISTINCT FROM trim(p_responsable_numero)
      OR v_guardados IS DISTINCT FROM v_items THEN RAISE EXCEPTION 'idempotencia_extraordinaria_invalida'; END IF;
    RETURN NEXT v_existente; RETURN;
  END IF;
  -- Se decide la ventana de entrega, sin reabrir el corte general del turno.
  IF p_entrega_programada_en IS NULL OR p_entrega_programada_en <= clock_timestamp()
    OR timezone('America/Mexico_City',p_entrega_programada_en)::date <> v_hoy THEN
    RAISE EXCEPTION 'entrega_extraordinaria_invalida';
  END IF;
  SELECT * INTO v_menu FROM public.menus_cobertura WHERE fecha=p_fecha AND activo=true;
  IF NOT FOUND THEN RAISE EXCEPTION 'menu_cobertura_no_disponible'; END IF;
  IF p_menu_version IS NULL OR p_menu_version IS DISTINCT FROM v_menu.actualizado_en THEN
    RAISE EXCEPTION 'menu_cobertura_desactualizado';
  END IF;
  SELECT * INTO v_responsable FROM public.empleados WHERE numero_empleado=trim(p_responsable_numero) AND activo=true;
  IF NOT FOUND THEN RAISE EXCEPTION 'responsable_no_encontrado'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_items) x
    WHERE x->>'opcion_id' IS NULL OR x->>'opcion_id' NOT IN ('especial_1','especial_2','especial_3')) THEN
    RAISE EXCEPTION 'opcion_especial_invalida';
  END IF;
  SELECT string_agg(numero,', ') INTO v_error FROM (
    SELECT trim(x->>'numero_empleado') AS numero FROM jsonb_array_elements(p_items) x
    GROUP BY trim(x->>'numero_empleado') HAVING count(*)>1
  ) repetidos;
  IF v_error IS NOT NULL THEN RAISE EXCEPTION 'empleados_repetidos:%',v_error; END IF;
  SELECT string_agg(coalesce(x->>'numero_empleado','(sin número)'),', ') INTO v_error
    FROM jsonb_array_elements(p_items) x LEFT JOIN public.empleados e
      ON e.numero_empleado=trim(x->>'numero_empleado') AND e.activo=true WHERE e.telefono IS NULL;
  IF v_error IS NOT NULL THEN RAISE EXCEPTION 'empleados_no_encontrados:%',v_error; END IF;
  SELECT string_agg(e.numero_empleado,', ') INTO v_error
    FROM jsonb_array_elements(p_items) x JOIN public.empleados e ON e.numero_empleado=trim(x->>'numero_empleado')
    JOIN public.solicitudes_cobertura_items i ON i.empleado_telefono=e.telefono AND i.fecha_servicio=p_fecha
    JOIN public.solicitudes_cobertura s ON s.id=i.solicitud_id
    WHERE s.turno=p_turno AND s.estado <> 'cancelada';
  IF v_error IS NOT NULL THEN RAISE EXCEPTION 'empleados_ya_asignados:%',v_error; END IF;
  SELECT string_agg(e.numero_empleado,', ') INTO v_error
    FROM jsonb_array_elements(p_items) x
    JOIN public.empleados e ON e.numero_empleado=trim(x->>'numero_empleado')
    JOIN public.pedidos r ON r.empleado_telefono=e.telefono AND r.fecha_menu=p_fecha AND r.turno=p_turno;
  IF v_error IS NOT NULL THEN RAISE EXCEPTION 'regular_mismo_turno:%',v_error; END IF;

  INSERT INTO public.solicitudes_cobertura (
    folio,fecha_servicio,supervisor_id,supervisor_numero_snapshot,supervisor_nombre_snapshot,
    responsable_telefono,responsable_numero_snapshot,responsable_nombre_snapshot,zona,turno,estado,
    origen,autorizado_por,motivo_autorizacion,entrega_programada_en,idempotencia,total_porciones
  ) VALUES (
    p_folio,p_fecha,NULL,p_autorizado_por,CASE WHEN p_autorizado_por='gerente' THEN 'Gerente' ELSE 'Administrador' END,
    v_responsable.telefono,v_responsable.numero_empleado,v_responsable.nombre,p_zona,p_turno,'confirmada',
    'extraordinaria',p_autorizado_por,trim(p_motivo),p_entrega_programada_en,p_idempotencia,jsonb_array_length(p_items)
  ) RETURNING id INTO v_id;
  INSERT INTO public.solicitudes_cobertura_items (
    solicitud_id,fecha_servicio,empleado_telefono,empleado_numero_snapshot,empleado_nombre_snapshot,opcion_id,opcion_texto
  ) SELECT v_id,p_fecha,e.telefono,e.numero_empleado,e.nombre,x->>'opcion_id',
    CASE x->>'opcion_id' WHEN 'especial_1' THEN v_menu.opcion_1 WHEN 'especial_2' THEN v_menu.opcion_2 ELSE v_menu.opcion_3 END
    FROM jsonb_array_elements(p_items) x JOIN public.empleados e ON e.numero_empleado=trim(x->>'numero_empleado') AND e.activo=true;
  RETURN QUERY SELECT * FROM public.solicitudes_cobertura WHERE id=v_id;
END;
$$;
