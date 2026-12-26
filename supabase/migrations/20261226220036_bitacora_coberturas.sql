-- Cada edición conserva su propia revisión. La recepción se mide en el servidor.
create table public.glovis_historial_b (
  revision uuid primary key,
  fecha date not null, numero text not null, nombre text not null, zona text not null,
  platillo text not null, solicitud timestamptz, bandeja timestamptz not null,
  visible timestamptz, reemplazada timestamptz
);
create index glovis_historial_b_fecha on public.glovis_historial_b(fecha);
create table public.glovis_historial_push (
  fecha date not null, perfil text not null, resultado text not null, registrado timestamptz,
  primary key(fecha,perfil)
);
alter table public.glovis_historial_b enable row level security;
alter table public.glovis_historial_push enable row level security;
revoke all on public.glovis_historial_b,public.glovis_historial_push from public,anon,authenticated;
grant select,insert,update on public.glovis_historial_b,public.glovis_historial_push to service_role;

create function public.glovis_historico_b() returns trigger language plpgsql security invoker set search_path='' as $$
begin
  if tg_op='UPDATE' then
    if old.revision=new.revision then return new; end if;
    update public.glovis_historial_b set reemplazada=new.registrado_en where revision=old.revision;
  end if;
  insert into public.glovis_historial_b(revision,fecha,numero,nombre,zona,platillo,solicitud,bandeja)
    select new.revision,new.fecha,e.numero_empleado,e.nombre,new.zona,new.platillo,statement_timestamp(),new.registrado_en
    from public.empleados e where e.telefono=new.telefono;
  return new;
end; $$;
create trigger glovis_historico_b after insert or update of revision on public.glovis_bandeja
for each row execute function public.glovis_historico_b();
insert into public.glovis_historial_b(revision,fecha,numero,nombre,zona,platillo,bandeja)
select b.revision,b.fecha,coalesce(e.numero_empleado,'—'),coalesce(e.nombre,'—'),b.zona,b.platillo,b.registrado_en
from public.glovis_bandeja b join public.empleados e on e.telefono=b.telefono on conflict do nothing;

create function public.glovis_historico_push() returns trigger language plpgsql security invoker set search_path='' as $$
begin
  if new.ultimo_dia is not null and new.resultado is not null then
    insert into public.glovis_historial_push values(new.ultimo_dia,new.perfil,new.resultado,clock_timestamp())
      on conflict(fecha,perfil) do update set resultado=excluded.resultado,registrado=excluded.registrado;
  end if;
  return new;
end; $$;
create trigger glovis_historico_push after update of ultimo_dia,resultado on public.glovis_push_avisos
for each row execute function public.glovis_historico_push();
insert into public.glovis_historial_push(fecha,perfil,resultado)
select ultimo_dia,perfil,resultado from public.glovis_push_avisos where ultimo_dia is not null and resultado is not null
on conflict do nothing;

-- Solo se registran revisiones que siguen en la bandeja de hoy.
create function public.glovis_bandeja_visible(p_supervisor bigint,p_revisiones uuid[])
returns void language sql security invoker set search_path='' as $$
  update public.glovis_historial_b h set visible=clock_timestamp()
    where h.visible is null and h.revision=any(p_revisiones)
      and h.fecha=timezone('America/Mexico_City',now())::date and h.reemplazada is null
      and exists(select 1 from public.supervisores_cobertura s join public.empleados e on e.telefono=s.empleado_telefono
        where s.id=p_supervisor and s.activo and e.activo and e.numero_empleado='10129'
        and s.vigente_desde<=h.fecha and (s.vigente_hasta is null or s.vigente_hasta>=h.fecha));
$$;

create function public.glovis_bitacora_b(p_fecha date) returns jsonb
language sql security invoker set search_path='' as $$
with filas as (
  select h.numero,h.nombre,h.zona,h.platillo,h.revision,h.solicitud,h.bandeja,h.visible,
    case when h.reemplazada is not null then 'Sustituida'
         when s.estado='cancelada' then 'Cancelada'
         when b.estado='pendiente' and now()>=(p_fecha+time '14:00') at time zone 'America/Mexico_City' then 'Vencida'
         when b.estado='aprobada' then 'Aprobada' when b.estado='rechazada' then 'Rechazada'
         else 'Pendiente' end as estado,
    coalesce(h.reemplazada,s.cancelado_en,b.resuelto_en) as accion,
    coalesce(s.autorizado_por,s.supervisor_numero_snapshot,e.numero_empleado) as actor,
    s.folio,s.motivo_autorizacion as motivo,'Solicitud' as origen,
    coalesce(b.menu_version=m.actualizado_en and m.activo and u.activo,false) as vigente,
    b.resuelto_en as decision,b.opcion
  from public.glovis_historial_b h left join public.glovis_bandeja b using(revision)
  left join public.empleados u on u.telefono=b.telefono
  left join public.menus_cobertura m on m.fecha=b.fecha
  left join public.solicitudes_cobertura s on s.id=b.folio_id
  left join public.supervisores_cobertura sup on sup.id=b.supervisor_id
  left join public.empleados e on e.telefono=sup.empleado_telefono
  where h.fecha=p_fecha
  union all
  select i.empleado_numero_snapshot,i.empleado_nombre_snapshot,s.zona,i.opcion_texto,null,null,null,null,
    case when s.estado='cancelada' then 'Cancelada' else 'Confirmada' end,
    coalesce(s.cancelado_en,s.creado_en),coalesce(s.autorizado_por,s.supervisor_numero_snapshot),
    s.folio,s.motivo_autorizacion,case when s.origen='extraordinaria' then 'Extraordinaria' else 'Manual' end,false,s.creado_en,i.opcion_id
  from public.solicitudes_cobertura s join public.solicitudes_cobertura_items i on i.solicitud_id=s.id
  where s.fecha_servicio=p_fecha and s.turno='turno_b' and not exists
    (select from public.glovis_bandeja b where b.folio_id=s.id and b.telefono=i.empleado_telefono)
)
select jsonb_build_object('fecha',p_fecha,'ahora',timezone('America/Mexico_City',now()),
  'filas',coalesce((select jsonb_agg(f order by coalesce(f.bandeja,f.accion),f.numero) from filas f),'[]'::jsonb),
  'avisos',coalesce((select jsonb_agg(p) from public.glovis_historial_push p where p.fecha=p_fecha),'[]'::jsonb),
  'menu',(select jsonb_build_object('version',actualizado_en,'opciones',jsonb_build_array(opcion_1,opcion_2,opcion_3))
    from public.menus_cobertura where fecha=p_fecha and activo));
$$;
revoke all on function public.glovis_bitacora_b(date),public.glovis_bandeja_visible(bigint,uuid[]),
 public.glovis_historico_push(),public.glovis_historico_b() from public,anon,authenticated;
grant execute on function public.glovis_bitacora_b(date),public.glovis_bandeja_visible(bigint,uuid[]) to service_role;
ALTER TABLE public.solicitudes_cobertura DROP CONSTRAINT cobertura_origen_autorizado;
ALTER TABLE public.solicitudes_cobertura ADD CONSTRAINT cobertura_origen_autorizado CHECK (
  (origen='supervisor' AND supervisor_id IS NOT NULL AND autorizado_por IS NULL AND motivo_autorizacion IS NULL
    AND ((entrega_programada_en IS NULL AND idempotencia IS NULL)
      OR (entrega_programada_en IS NOT NULL AND idempotencia IS NOT NULL)))
  OR
  (origen='extraordinaria' AND supervisor_id IS NULL AND autorizado_por IN ('admin','gerente','diana')
    AND autorizado_por IS NOT NULL AND motivo_autorizacion IS NOT NULL
    AND length(trim(motivo_autorizacion)) BETWEEN 5 AND 500
    AND entrega_programada_en IS NOT NULL AND idempotencia IS NOT NULL)
);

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
  IF p_autorizado_por IS NULL OR p_autorizado_por NOT IN ('admin','gerente','diana') THEN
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
  IF p_autorizado_por='diana' THEN
    IF p_turno<>'turno_b' OR p_responsable_numero IS DISTINCT FROM '10129'
       OR clock_timestamp() < (p_fecha+time '14:00') AT TIME ZONE 'America/Mexico_City'
       OR p_entrega_programada_en IS DISTINCT FROM ((p_fecha+CASE WHEN p_zona='zona_vdc' THEN time '18:00' ELSE time '17:30' END) AT TIME ZONE 'America/Mexico_City')
       THEN RAISE EXCEPTION 'ventana_diana'; END IF;
    IF EXISTS (
      SELECT FROM jsonb_array_elements(p_items) x
      LEFT JOIN public.empleados e ON e.numero_empleado=trim(x->>'numero_empleado')
      LEFT JOIN public.glovis_bandeja b ON b.fecha=p_fecha AND b.telefono=e.telefono
      WHERE coalesce(x->>'numero_empleado','') !~ '^[0-9]+$'
        OR (b.revision IS NULL AND x->>'revision' IS NOT NULL)
        OR (b.revision IS NOT NULL AND (b.estado<>'pendiente' OR b.revision::text IS DISTINCT FROM x->>'revision'
          OR b.zona<>p_zona OR b.opcion IS DISTINCT FROM x->>'opcion_id' OR b.menu_version IS DISTINCT FROM p_menu_version))
    ) THEN RAISE EXCEPTION 'revision_diana'; END IF;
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

  IF p_autorizado_por='diana' AND clock_timestamp()>=p_entrega_programada_en THEN RAISE EXCEPTION 'ventana_diana'; END IF;
  INSERT INTO public.solicitudes_cobertura (
    folio,fecha_servicio,supervisor_id,supervisor_numero_snapshot,supervisor_nombre_snapshot,
    responsable_telefono,responsable_numero_snapshot,responsable_nombre_snapshot,zona,turno,estado,
    origen,autorizado_por,motivo_autorizacion,entrega_programada_en,idempotencia,total_porciones
  ) VALUES (
    p_folio,p_fecha,NULL,p_autorizado_por,CASE WHEN p_autorizado_por='diana' THEN 'Diana Ibarra' WHEN p_autorizado_por='gerente' THEN 'Gerente' ELSE 'Administrador' END,
    v_responsable.telefono,v_responsable.numero_empleado,v_responsable.nombre,p_zona,p_turno,'confirmada',
    'extraordinaria',p_autorizado_por,trim(p_motivo),p_entrega_programada_en,p_idempotencia,jsonb_array_length(p_items)
  ) RETURNING id INTO v_id;
  INSERT INTO public.solicitudes_cobertura_items (
    solicitud_id,fecha_servicio,empleado_telefono,empleado_numero_snapshot,empleado_nombre_snapshot,opcion_id,opcion_texto
  ) SELECT v_id,p_fecha,e.telefono,e.numero_empleado,e.nombre,x->>'opcion_id',
    CASE x->>'opcion_id' WHEN 'especial_1' THEN v_menu.opcion_1 WHEN 'especial_2' THEN v_menu.opcion_2 ELSE v_menu.opcion_3 END
    FROM jsonb_array_elements(p_items) x JOIN public.empleados e ON e.numero_empleado=trim(x->>'numero_empleado') AND e.activo=true;
  IF p_autorizado_por='diana' THEN
    UPDATE public.glovis_bandeja b SET estado='aprobada',resuelto_en=clock_timestamp(),folio_id=v_id
    FROM public.solicitudes_cobertura_items i
    WHERE i.solicitud_id=v_id AND i.empleado_telefono=b.telefono AND b.fecha=p_fecha AND b.estado='pendiente';
  END IF;
  RETURN QUERY SELECT * FROM public.solicitudes_cobertura WHERE id=v_id;
END;
$$;
