-- Director general de barras administra la gente de la Barra (15 dic 2026). Se puede correr más de una vez.
-- Igual que un director operativo, pero sobre las áreas de Barra de todas las sedes: crea, edita y desactiva
-- líderes y auxiliares, y solo les puede dar áreas de Barra. No toca a nadie de Cocina, Servicio ni oficina.

-- Áreas que quien llama puede repartir: el chef todas; el director las de sus sedes; el de barras las Barras.
create or replace function public.usuarios_mis_areas()
returns setof uuid language sql stable security definer set search_path = public as $$
  select a.id from public.areas a
  where public.is_super_admin()
     or a.location_id in (select public.usuarios_mis_sedes())
     or (a.name ilike 'barra%' and exists (select 1 from public.profiles me
           where me.id = auth.uid() and me.cargo = 'barras' and coalesce(me.activo, true)));
$$;

-- ¿Quien llama administra gente? (chef, director operativo o director de barras)
create or replace function public.usuarios_es_gestor()
returns boolean language sql stable security definer set search_path = public as $$
  select public.is_super_admin() or exists (select 1 from public.profiles me where me.id = auth.uid()
    and coalesce(me.activo, true) and (me.role = 'admin' or me.cargo = 'barras'));
$$;

create or replace function public.usuarios_puede_gestionar(p_user uuid)
returns boolean language plpgsql stable security definer set search_path = public as $$
declare u public.profiles;
begin
  if auth.uid() is null then return false; end if;
  if public.is_super_admin() then return true; end if;
  if not public.usuarios_es_gestor() then return false; end if;
  if p_user = auth.uid() then return false; end if;
  select * into u from public.profiles where id = p_user;
  if not found then return false; end if;
  if u.is_super_admin or u.role = 'admin' or coalesce(u.cargo, 'auxiliar') not in ('lider', 'auxiliar')
     or u.es_rrhh or u.es_mercadeo or u.edita_seguimiento_eventos or u.es_facturas or u.es_informes or coalesce(u.es_shows, false) then
    return false;
  end if;
  -- Todas sus áreas deben ser de las que quien llama maneja.
  if exists (select 1 from public.user_areas ua where ua.user_id = p_user and ua.area_id not in (select public.usuarios_mis_areas())) then
    return false;
  end if;
  if exists (select 1 from public.user_areas ua where ua.user_id = p_user) then return true; end if;
  -- Sin ninguna área: solo si la cuenta es recién creada (la acaba de crear quien llama).
  return exists (select 1 from auth.users au where au.id = p_user and au.created_at > now() - interval '15 minutes');
end $$;

drop function if exists public.usuarios_sedes();
create or replace function public.usuarios_sedes()
returns table (location_id uuid, location_name text, slug text, area_id uuid, area_name text, modules jsonb)
language sql stable security definer set search_path = public as $$
  select l.id, l.name, l.slug, a.id, a.name, to_jsonb(a.modules)
  from public.locations l join public.areas a on a.location_id = l.id
  where a.id in (select public.usuarios_mis_areas())
  order by l.name, a.created_at;
$$;

create or replace function public.usuario_guardar(p_user uuid, p_cargo text, p_sedes uuid[], p_areas uuid[], p_extras text[])
returns void language plpgsql security definer set search_path = public as $$
declare
  v_super boolean := public.is_super_admin();
  v_dir boolean;
  v_areas uuid[];
  v_lider boolean := p_cargo in ('lider', 'barras');
  v_toca_accesos boolean := p_cargo in ('director', 'lider', 'auxiliar', 'barras');
begin
  if auth.uid() is null then raise exception 'Inicia sesión primero'; end if;
  v_dir := not v_super and public.usuarios_es_gestor();
  if not v_super and not v_dir then raise exception 'No tienes permiso para administrar usuarios'; end if;
  if p_cargo is null or p_cargo not in ('director','lider','auxiliar','chef','barras','rrhh','comercial','mercadeo') then
    raise exception 'Cargo no válido';
  end if;
  if not exists (select 1 from public.profiles where id = p_user) then raise exception 'Esa persona no existe'; end if;
  if p_user = auth.uid() and p_cargo <> 'chef' then raise exception 'No puedes cambiar tu propio cargo'; end if;
  if v_dir then
    if p_cargo not in ('lider', 'auxiliar') then raise exception 'Solo puedes asignar líderes y auxiliares'; end if;
    if not public.usuarios_puede_gestionar(p_user) then raise exception 'Esa persona no es de las áreas que manejas'; end if;
    if exists (select 1 from unnest(coalesce(p_areas, '{}')) x where x not in (select public.usuarios_mis_areas())) then
      raise exception 'Solo puedes dar áreas que manejas';
    end if;
  end if;

  if p_cargo = 'director' then
    if coalesce(array_length(p_sedes, 1), 0) = 0 then raise exception 'Marca la sede que dirige'; end if;
    select coalesce(array_agg(a.id), '{}') into v_areas from public.areas a where a.location_id = any(p_sedes);
  elsif p_cargo in ('lider', 'auxiliar') then
    if coalesce(array_length(p_areas, 1), 0) = 0 then raise exception 'Marca al menos un área'; end if;
    select coalesce(array_agg(a.id), '{}') into v_areas from public.areas a where a.id = any(p_areas);
  elsif p_cargo = 'barras' then
    select coalesce(array_agg(a.id), '{}') into v_areas from public.areas a where a.name ilike 'barra%';
  end if;

  if v_toca_accesos then
    delete from public.user_areas where user_id = p_user and not (area_id = any(v_areas));
    insert into public.user_areas (user_id, area_id)
      select p_user, x from unnest(v_areas) x
      where not exists (select 1 from public.user_areas ua where ua.user_id = p_user and ua.area_id = x);
    update public.user_areas set lider_horarios = v_lider where user_id = p_user;
    delete from public.user_locations ul where ul.user_id = p_user
      and not exists (select 1 from public.areas a where a.id = any(v_areas) and a.location_id = ul.location_id);
    insert into public.user_locations (user_id, location_id)
      select distinct p_user, a.location_id from public.areas a where a.id = any(v_areas)
      and not exists (select 1 from public.user_locations ul where ul.user_id = p_user and ul.location_id = a.location_id);
  elsif p_cargo = 'comercial' then
    insert into public.user_locations (user_id, location_id)
      select p_user, l.id from public.locations l where l.slug = 'eventos'
      and not exists (select 1 from public.user_locations ul where ul.user_id = p_user and ul.location_id = l.id);
    insert into public.user_areas (user_id, area_id)
      select p_user, a.id from public.areas a join public.locations l on l.id = a.location_id where l.slug = 'eventos'
      and not exists (select 1 from public.user_areas ua where ua.user_id = p_user and ua.area_id = a.id);
  end if;

  update public.profiles set
    cargo = p_cargo,
    role = case when p_cargo in ('chef', 'director') then 'admin' else 'cocina' end,
    is_super_admin = (p_cargo = 'chef'),
    es_rrhh = (p_cargo = 'rrhh'),
    es_mercadeo = (p_cargo = 'mercadeo'),
    edita_seguimiento_eventos = (p_cargo = 'comercial'),
    es_facturas = case when v_super then 'facturas' = any(coalesce(p_extras, '{}')) else es_facturas end,
    es_informes = case when v_super then 'informes' = any(coalesce(p_extras, '{}')) else es_informes end,
    es_shows = case when v_super then 'shows' = any(coalesce(p_extras, '{}')) else es_shows end,
    modulos_permitidos = case when p_cargo = 'auxiliar'
      then array['recetario', 'produccion', 'cronograma', 'bajas', 'facturas', 'marcacion'] else null end
  where id = p_user;
end $$;

revoke execute on function public.usuarios_mis_areas() from public, anon;
revoke execute on function public.usuarios_es_gestor() from public, anon;
revoke execute on function public.usuarios_sedes() from public, anon;
grant execute on function public.usuarios_mis_areas() to authenticated;
grant execute on function public.usuarios_es_gestor() to authenticated;
grant execute on function public.usuarios_sedes() to authenticated;

notify pgrst, 'reload schema';
select p.name, (select count(*) from public.areas a where a.name ilike 'barra%') as barras_que_maneja
from public.profiles p where p.cargo = 'barras';
