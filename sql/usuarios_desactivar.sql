-- Desactivar usuarios (14 dic 2026). Se puede correr más de una vez. No borra a nadie.
-- Desactivar: la persona ya no puede entrar (la función usuarios-admin bloquea su cuenta), pierde todos sus accesos
-- y deja de recibir notificaciones. Su nombre queda en todo lo que registró (producción, bajas, facturas, horarios).
-- Desactiva: el chef a cualquiera (menos a sí mismo); el director solo a líderes y auxiliares de su sede.
-- Reactivar: solo el chef ejecutivo; luego se le asigna de nuevo el cargo y el área en la ficha.
alter table public.profiles add column if not exists activo boolean not null default true;
alter table public.profiles add column if not exists desactivado_at timestamptz;
alter table public.profiles add column if not exists desactivado_por text;

create or replace function public.usuario_desactivar(p_user uuid, p_activo boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Inicia sesión primero'; end if;
  if p_user = auth.uid() then raise exception 'No puedes desactivarte a ti mismo'; end if;
  if not exists (select 1 from public.profiles where id = p_user) then raise exception 'Esa persona no existe'; end if;
  if p_activo then
    if not public.is_super_admin() then raise exception 'Solo el chef ejecutivo puede reactivar usuarios'; end if;
    update public.profiles set activo = true, desactivado_at = null, desactivado_por = null where id = p_user;
    return;
  end if;
  if not public.usuarios_puede_gestionar(p_user) then raise exception 'No puedes desactivar a esa persona'; end if;
  delete from public.user_areas where user_id = p_user;
  delete from public.user_locations where user_id = p_user;
  delete from public.push_suscripciones where user_id = p_user;
  update public.profiles set activo = false, desactivado_at = now(),
    desactivado_por = (select coalesce(nullif(trim(name), ''), email) from public.profiles where id = auth.uid())
  where id = p_user;
end $$;
revoke execute on function public.usuario_desactivar(uuid, boolean) from public, anon;
grant execute on function public.usuario_desactivar(uuid, boolean) to authenticated;

-- La lista ahora dice si la persona está activa.
drop function if exists public.usuarios_listar();
create or replace function public.usuarios_listar()
returns table (id uuid, name text, email text, cargo text, role text, is_super_admin boolean,
               es_rrhh boolean, es_facturas boolean, es_mercadeo boolean, es_informes boolean, es_shows boolean,
               edita_eventos boolean, sedes uuid[], areas uuid[], lideres uuid[], puede boolean, created_at timestamptz,
               activo boolean, desactivado_at timestamptz, desactivado_por text)
language sql stable security definer set search_path = public as $$
  select p.id, p.name, p.email, p.cargo, p.role, p.is_super_admin,
         coalesce(p.es_rrhh, false), coalesce(p.es_facturas, false), coalesce(p.es_mercadeo, false),
         coalesce(p.es_informes, false), coalesce(p.es_shows, false), coalesce(p.edita_seguimiento_eventos, false),
         coalesce((select array_agg(ul.location_id) from public.user_locations ul where ul.user_id = p.id), '{}'),
         coalesce((select array_agg(ua.area_id) from public.user_areas ua where ua.user_id = p.id), '{}'),
         coalesce((select array_agg(ua.area_id) from public.user_areas ua where ua.user_id = p.id and ua.lider_horarios), '{}'),
         public.usuarios_puede_gestionar(p.id), p.created_at, p.activo, p.desactivado_at, p.desactivado_por
  from public.profiles p
  where public.is_super_admin() or (p.activo and public.usuarios_puede_gestionar(p.id))
  order by p.activo desc, p.name;
$$;
revoke execute on function public.usuarios_listar() from public, anon;
grant execute on function public.usuarios_listar() to authenticated;

notify pgrst, 'reload schema';
select count(*) filter (where activo) as activos, count(*) filter (where not activo) as desactivados from public.profiles;
