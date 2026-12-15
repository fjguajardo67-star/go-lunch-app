begin;
set local lock_timeout = '3s';
create table if not exists public.glovis_publicaciones (
  id uuid primary key default gen_random_uuid(),
  tipo text not null check (tipo in ('Promoción','Noticia','Nuevo platillo')),
  titulo text not null check (length(trim(titulo)) between 1 and 90),
  descripcion text not null default '' check (length(descripcion) <= 400),
  imagen text check (imagen = 'chef' or (length(imagen) <= 650000 and imagen like '/9j/%')),
  tiene_imagen boolean generated always as (imagen is not null) stored,
  inicio date not null,
  fin date check (fin >= inicio),
  activa boolean not null default false,
  destacada boolean not null default false,
  vistas bigint not null default 0,
  actualizado timestamptz not null default now()
);
alter table public.glovis_publicaciones enable row level security;
revoke all on public.glovis_publicaciones from public, anon, authenticated;
grant select, insert, update on public.glovis_publicaciones to service_role;

create or replace function public.glovis_vista_publicacion(p_id uuid, p_fecha date)
returns void language sql security invoker set search_path = '' as $$
  update public.glovis_publicaciones set vistas = vistas + 1
  where id = p_id and activa and inicio <= p_fecha and (fin is null or fin >= p_fecha);
$$;
revoke all on function public.glovis_vista_publicacion(uuid,date) from public, anon, authenticated;
grant execute on function public.glovis_vista_publicacion(uuid,date) to service_role;

insert into public.glovis_publicaciones (id,tipo,titulo,descripcion,imagen,inicio,activa,destacada)
values ('cc7889a6-b88b-4f02-8cd6-e23ad1cd8f56','Nuevo platillo','Ensalada del Chef',
'Lechugas mixtas, carnes frías, queso rallado y rebanadas de huevo duro.',
'chef','2026-12-15',true,true) on conflict (id) do nothing;
commit;
