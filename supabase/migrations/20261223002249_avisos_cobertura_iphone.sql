-- Credenciales de envío generadas por el servidor. Una instalación por destinatario.
create table public.glovis_push_claves (
  id integer primary key check(id=1),
  publica text not null,
  privada text not null
);
create table public.glovis_push_avisos (
  perfil text primary key check(perfil in ('diana','10129')),
  instalacion uuid not null default gen_random_uuid(),
  suscripcion jsonb,
  supervisor_id bigint,
  version_sesion integer,
  ultimo_dia date,
  resultado text,
  actualizado timestamptz not null default now()
);
alter table public.glovis_push_claves enable row level security;
alter table public.glovis_push_avisos enable row level security;
revoke all on public.glovis_push_claves,public.glovis_push_avisos from public,anon,authenticated;
grant select,insert on public.glovis_push_claves to service_role;
grant select,insert,update on public.glovis_push_avisos to service_role;

-- Reserva atómica para evitar dos envíos al reiniciar o solapar procesos.
create function public.glovis_reservar_alertas()
returns table(destino text,dispositivo uuid,datos jsonb)
language sql security invoker set search_path='' as $$
  with local as (select timezone('America/Mexico_City',statement_timestamp()) as hora)
  update public.glovis_push_avisos a
    set ultimo_dia=l.hora::date,resultado='reservado'
    from local l
    where l.hora::time >= time '13:30' and l.hora::time < time '13:31'
      and a.suscripcion is not null and a.ultimo_dia is distinct from l.hora::date
      and exists(select 1 from public.glovis_bandeja b where b.fecha=l.hora::date and b.estado='pendiente')
      and (a.perfil='diana' or exists(
        select 1 from public.supervisores_cobertura s join public.empleados e on e.telefono=s.empleado_telefono
        where s.id=a.supervisor_id and e.numero_empleado='10129' and e.activo and s.activo
          and coalesce(s.version_sesion,1)=a.version_sesion and s.vigente_desde<=l.hora::date
          and (s.vigente_hasta is null or s.vigente_hasta>=l.hora::date)))
    returning a.perfil,a.instalacion,a.suscripcion;
$$;
revoke all on function public.glovis_reservar_alertas() from public,anon,authenticated;
grant execute on function public.glovis_reservar_alertas() to service_role;
