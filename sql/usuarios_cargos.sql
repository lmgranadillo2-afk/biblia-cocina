-- Usuarios por cargo (14 dic 2026). Se puede correr más de una vez. No borra usuarios ni datos.
--
-- Cada persona tiene un cargo y el cargo pone solo los permisos:
--   Operación en una sede:  director (admin de sus sedes) · lider (todo lo de su área + su horario) · auxiliar
--   Oficina (todas las sedes): chef (super admin) · barras (líder de la Barra de cada sede) · rrhh · comercial · mercadeo
-- Extras opcionales que solo da el chef ejecutivo: Facturas, Informes, Shows.
--
-- El director (rol admin) administra solo a la gente de SUS sedes y solo como líder o auxiliar:
-- no puede tocar a otros directores, a la oficina ni al chef, ni darse permisos a sí mismo.
-- Todo cambio de accesos pasa por usuario_guardar(), que revisa estas reglas en la base.

alter table public.profiles add column if not exists cargo text;
alter table public.profiles drop constraint if exists profiles_cargo_chk;
alter table public.profiles add constraint profiles_cargo_chk
  check (cargo is null or cargo in ('director','lider','auxiliar','chef','barras','rrhh','comercial','mercadeo'));

-- Cargo de los usuarios actuales según lo que tienen hoy. Los que no se pueden deducir quedan "Sin cargo"
-- para asignarlo en la ficha (no se les cambia nada de lo que ven hoy).
update public.profiles p set cargo = case
    when p.is_super_admin then 'chef'
    when p.es_rrhh then 'rrhh'
    when p.es_mercadeo then 'mercadeo'
    when p.edita_seguimiento_eventos then 'comercial'
    when p.role = 'admin' then 'director'
    when exists (select 1 from public.user_areas ua where ua.user_id = p.id and ua.lider_horarios) then 'lider'
    else null end
where p.cargo is null;

-- Sedes que administra quien llama: el super admin todas; un admin (director) las suyas.
create or replace function public.usuarios_mis_sedes()
returns setof uuid language sql stable security definer set search_path = public as $$
  select l.id from public.locations l
  where public.is_super_admin()
     or (exists (select 1 from public.profiles me where me.id = auth.uid() and me.role = 'admin')
         and exists (select 1 from public.user_locations ul where ul.user_id = auth.uid() and ul.location_id = l.id));
$$;

-- ¿Quien llama puede administrar a esta persona?
-- Super admin: a todos. Director: solo a líderes y auxiliares (o sin cargo) que no sean admin ni oficina,
-- cuyas áreas estén todas en sus sedes. Una cuenta recién creada sin accesos (menos de 15 min) también.
create or replace function public.usuarios_puede_gestionar(p_user uuid)
returns boolean language plpgsql stable security definer set search_path = public as $$
declare u public.profiles;
begin
  if auth.uid() is null then return false; end if;
  if public.is_super_admin() then return true; end if;
  if not exists (select 1 from public.profiles me where me.id = auth.uid() and me.role = 'admin') then return false; end if;
  if p_user = auth.uid() then return false; end if;
  select * into u from public.profiles where id = p_user;
  if not found then return false; end if;
  if u.is_super_admin or u.role = 'admin' or coalesce(u.cargo, 'auxiliar') not in ('lider', 'auxiliar')
     or u.es_rrhh or u.es_mercadeo or u.edita_seguimiento_eventos or u.es_facturas or u.es_informes or coalesce(u.es_shows, false) then
    return false;
  end if;
  if exists (select 1 from public.user_areas ua join public.areas a on a.id = ua.area_id
             where ua.user_id = p_user and a.location_id not in (select public.usuarios_mis_sedes())) then
    return false;
  end if;
  if exists (select 1 from public.user_areas ua join public.areas a on a.id = ua.area_id
             where ua.user_id = p_user and a.location_id in (select public.usuarios_mis_sedes())) then
    return true;
  end if;
  -- Sin ninguna área: solo si la cuenta es recién creada (la acaba de crear este director).
  return exists (select 1 from auth.users au where au.id = p_user and au.created_at > now() - interval '15 minutes');
end $$;

-- Lista de la pantalla Usuarios (solo lo que quien llama puede ver y administrar).
drop function if exists public.usuarios_listar();
create or replace function public.usuarios_listar()
returns table (id uuid, name text, email text, cargo text, role text, is_super_admin boolean,
               es_rrhh boolean, es_facturas boolean, es_mercadeo boolean, es_informes boolean, es_shows boolean,
               edita_eventos boolean, sedes uuid[], areas uuid[], lideres uuid[], puede boolean, created_at timestamptz)
language sql stable security definer set search_path = public as $$
  select p.id, p.name, p.email, p.cargo, p.role, p.is_super_admin,
         coalesce(p.es_rrhh, false), coalesce(p.es_facturas, false), coalesce(p.es_mercadeo, false),
         coalesce(p.es_informes, false), coalesce(p.es_shows, false), coalesce(p.edita_seguimiento_eventos, false),
         coalesce((select array_agg(ul.location_id) from public.user_locations ul where ul.user_id = p.id), '{}'),
         coalesce((select array_agg(ua.area_id) from public.user_areas ua where ua.user_id = p.id), '{}'),
         coalesce((select array_agg(ua.area_id) from public.user_areas ua where ua.user_id = p.id and ua.lider_horarios), '{}'),
         public.usuarios_puede_gestionar(p.id), p.created_at
  from public.profiles p
  where public.is_super_admin() or public.usuarios_puede_gestionar(p.id)
  order by p.name;
$$;

-- Sedes y áreas que quien llama puede repartir.
drop function if exists public.usuarios_sedes();
create or replace function public.usuarios_sedes()
returns table (location_id uuid, location_name text, slug text, area_id uuid, area_name text, modules jsonb)
language sql stable security definer set search_path = public as $$
  select l.id, l.name, l.slug, a.id, a.name, to_jsonb(a.modules)
  from public.locations l join public.areas a on a.location_id = l.id
  where l.id in (select public.usuarios_mis_sedes())
  order by l.name, a.created_at;
$$;

-- Guarda el cargo y los accesos de una persona, revisando las reglas.
--   p_sedes: para director (sus sedes completas). p_areas: para líder y auxiliar. p_extras: facturas/informes/shows.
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
  v_dir := not v_super and exists (select 1 from public.profiles me where me.id = auth.uid() and me.role = 'admin');
  if not v_super and not v_dir then raise exception 'No tienes permiso para administrar usuarios'; end if;
  if p_cargo is null or p_cargo not in ('director','lider','auxiliar','chef','barras','rrhh','comercial','mercadeo') then
    raise exception 'Cargo no válido';
  end if;
  if not exists (select 1 from public.profiles where id = p_user) then raise exception 'Esa persona no existe'; end if;
  if p_user = auth.uid() and p_cargo <> 'chef' then raise exception 'No puedes cambiar tu propio cargo'; end if;
  if v_dir then
    if p_cargo not in ('lider', 'auxiliar') then raise exception 'Un director solo puede asignar líderes y auxiliares'; end if;
    if not public.usuarios_puede_gestionar(p_user) then raise exception 'Esa persona no es de tu sede'; end if;
    if exists (select 1 from public.areas a where a.id = any(coalesce(p_areas, '{}'))
               and a.location_id not in (select public.usuarios_mis_sedes())) then
      raise exception 'Solo puedes dar áreas de tu sede';
    end if;
  end if;

  -- Áreas según el cargo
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
    -- Comercial y eventos: entra al punto Eventos y a sus áreas (sin quitarle lo que ya tenga).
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

revoke execute on function public.usuarios_mis_sedes() from public, anon;
revoke execute on function public.usuarios_puede_gestionar(uuid) from public, anon;
revoke execute on function public.usuarios_listar() from public, anon;
revoke execute on function public.usuarios_sedes() from public, anon;
revoke execute on function public.usuario_guardar(uuid, text, uuid[], uuid[], text[]) from public, anon;
grant execute on function public.usuarios_mis_sedes() to authenticated;
grant execute on function public.usuarios_puede_gestionar(uuid) to authenticated;
grant execute on function public.usuarios_listar() to authenticated;
grant execute on function public.usuarios_sedes() to authenticated;
grant execute on function public.usuario_guardar(uuid, text, uuid[], uuid[], text[]) to authenticated;

-- Los líderes del área también reciben el aviso de faltantes de facturas.
create or replace function public.factura_novedad_avisar(p_id uuid)
returns int language plpgsql security definer set search_path = public as $$
declare n public.facturas_novedades; f public.facturas; v_dest uuid; v_conv uuid; v_n int := 0; v_lugar text; v_texto text;
begin
  select * into n from public.facturas_novedades where id = p_id;
  if not found or auth.uid() is null or n.created_by is distinct from auth.uid() then return 0; end if;
  select * into f from public.facturas where id = n.factura_id;
  select l.name || ' · ' || a.name into v_lugar from public.areas a join public.locations l on l.id = a.location_id where a.id = n.area_id;
  v_texto := 'Novedad en factura' || coalesce(' ' || f.numero_factura, '') || coalesce(' de ' || f.proveedor, '') || ' (' || coalesce(v_lugar, '') || '): '
    || case n.tipo when 'falto' then 'FALTÓ' else 'DEVOLUCIÓN' end || ' ' || n.producto
    || coalesce(' · ' || trim(to_char(n.cantidad, 'FM999999990.###')) || coalesce(' ' || n.unidad, ''), '')
    || coalesce(E'\nNota: ' || n.nota, '') || E'\nRevísala en Facturas.';
  for v_dest in
    select distinct p.id from public.profiles p
    where p.id <> auth.uid() and (
      p.es_facturas
      or ((p.role = 'admin' or p.is_super_admin) and exists (select 1 from public.user_areas ua where ua.user_id = p.id and ua.area_id = n.area_id))
      or exists (select 1 from public.user_areas ua where ua.user_id = p.id and ua.area_id = n.area_id and ua.lider_horarios))
  loop
    insert into public.chat_conversaciones (tipo, usuario_a, usuario_b)
    values ('directo', least(auth.uid(), v_dest), greatest(auth.uid(), v_dest))
    on conflict (usuario_a, usuario_b) where tipo = 'directo' do nothing;
    select id into v_conv from public.chat_conversaciones
    where tipo = 'directo' and usuario_a = least(auth.uid(), v_dest) and usuario_b = greatest(auth.uid(), v_dest);
    insert into public.chat_mensajes (conversacion_id, autor_nombre, autor_area, texto)
    values (v_conv, public.nombre_usuario_actual(), v_lugar, v_texto);
    v_n := v_n + 1;
  end loop;
  return v_n;
end $$;

notify pgrst, 'reload schema';

-- Resultado: cuántas personas quedaron con cada cargo.
select coalesce(cargo, 'Sin cargo') as cargo, count(*) from public.profiles group by 1 order by 1;

-- Revisión: reglas que tienen hoy las tablas de accesos (para cerrar cualquier camino directo que salte las reglas de arriba).
select tablename, policyname, cmd, qual, with_check from pg_policies
where schemaname = 'public' and tablename in ('user_areas', 'user_locations', 'profiles') order by 1, 3;
