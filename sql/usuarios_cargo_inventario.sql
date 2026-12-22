-- Cargo "Ingresos al inventario" (decisiones de Miguel 22 dic 2026): para toda su sede, ve lo del Auxiliar
-- (recetario, producción, cronograma, bajas, subir facturas) y además, como un admin, marca producciones como
-- ingresadas o las anula, y marca bajas como ingresadas o las deniega. No entra a Admin (rol cocina).
-- Las bajas de "prueba" siguen con su regla (bajas_reglas_causa). Se puede correr más de una vez.

alter table public.profiles drop constraint if exists profiles_cargo_chk;
alter table public.profiles add constraint profiles_cargo_chk
  check (cargo is null or cargo in ('director','lider','auxiliar','chef','barras','rrhh','comercial','mercadeo','inventario'));

create or replace function public.es_ingresos_inv() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles me where me.id = auth.uid() and me.cargo = 'inventario' and coalesce(me.activo, true));
$$;
grant execute on function public.es_ingresos_inv() to authenticated;

CREATE OR REPLACE FUNCTION public.usuario_guardar(p_user uuid, p_cargo text, p_sedes uuid[], p_areas uuid[], p_extras text[])
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $$
declare
  v_super boolean := public.is_super_admin();
  v_dir boolean;
  v_areas uuid[];
  v_lider boolean := p_cargo in ('lider', 'barras');
  v_toca_accesos boolean := p_cargo in ('director', 'lider', 'auxiliar', 'barras', 'inventario');
begin
  if auth.uid() is null then raise exception 'Inicia sesión primero'; end if;
  v_dir := not v_super and public.usuarios_es_gestor();
  if not v_super and not v_dir then raise exception 'No tienes permiso para administrar usuarios'; end if;
  if p_cargo is null or p_cargo not in ('director','lider','auxiliar','chef','barras','rrhh','comercial','mercadeo','inventario') then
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

  if p_cargo in ('director', 'inventario') then
    if coalesce(array_length(p_sedes, 1), 0) = 0 then raise exception 'Marca la sede'; end if;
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
    modulos_permitidos = case when p_cargo in ('auxiliar', 'inventario')
      then array['recetario', 'produccion', 'cronograma', 'bajas', 'facturas', 'marcacion'] else null end
  where id = p_user;
end $$;

-- Producción: ver todas las del área y marcarlas ingresadas o anularlas.
drop policy if exists "acceso por area ve producciones" on public.productions;
create policy "acceso por area ve producciones" on public.productions for select
  using (has_area_access(area_id) and (created_by = auth.uid() or is_admin() or public.es_ingresos_inv()
    or exists (select 1 from user_areas ua where ua.user_id = auth.uid() and ua.area_id = productions.area_id and ua.lider_horarios)));
drop policy if exists "admin con acceso al area anula producciones" on public.productions;
create policy "admin con acceso al area anula producciones" on public.productions for update
  using (public.has_area_access(area_id) and (public.is_admin() or public.es_ingresos_inv()
    or (exists (select 1 from public.profiles me where me.id = auth.uid() and me.cargo = 'barras' and coalesce(me.activo, true))
        and exists (select 1 from public.areas a where a.id = productions.area_id and a.name ilike 'barra%'))))
  with check (public.has_area_access(area_id) and (public.is_admin() or public.es_ingresos_inv()
    or (exists (select 1 from public.profiles me where me.id = auth.uid() and me.cargo = 'barras' and coalesce(me.activo, true))
        and exists (select 1 from public.areas a where a.id = productions.area_id and a.name ilike 'barra%'))));

-- Bajas: ver todas las del área y marcarlas ingresadas o denegarlas.
drop policy if exists "acceso por area ve bajas" on public.bajas;
create policy "acceso por area ve bajas" on public.bajas for select
  using ((created_by = auth.uid() or is_admin() or public.es_ingresos_inv()) and has_location_access(location_id) and (area_id is null or has_area_access(area_id)));
drop policy if exists "admin del area resuelve bajas" on public.bajas;
create policy "admin del area resuelve bajas" on public.bajas for update
  using ((is_admin() or public.es_ingresos_inv()) and has_location_access(location_id) and (area_id is null or has_area_access(area_id)))
  with check ((is_admin() or public.es_ingresos_inv()) and has_location_access(location_id) and (area_id is null or has_area_access(area_id)));

notify pgrst, 'reload schema';
