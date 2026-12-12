-- Eventos: cada usuario de Eventos trabaja SOLO con sus eventos (los que creó) y no ve los de otro
-- (decisión de Miguel, 12 dic 2026). El super admin ve y edita todo. Los restaurantes siguen viendo los eventos
-- que se hacen en su punto. Gerencia/Informes (política informes_ver) no cambia. Montajes no cambia.
-- Eventos viejos sin creador: solo el super admin. No borra datos. Se puede correr más de una vez.

-- ¿El usuario actual es un usuario de Eventos (edita eventos) sin ser super admin?
create or replace function public.es_editor_eventos()
returns boolean language sql stable security definer set search_path = public as $$
  select not public.is_super_admin()
     and coalesce((select edita_seguimiento_eventos from public.profiles where id = auth.uid()), false);
$$;
revoke execute on function public.es_editor_eventos() from public, anon;
grant execute on function public.es_editor_eventos() to authenticated, service_role;

-- Responsable: al crear, la sesión iniciada; después no cambia, salvo que el super admin reasigne el evento
-- a otra persona (created_by), y entonces el responsable pasa a ser esa persona.
create or replace function public.eventos_responsable()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    if auth.uid() is not null then
      new.created_by := auth.uid();
      new.encargado := public.usuario_nombre_actual();
    end if;
    if coalesce(trim(new.encargado), '') = '' then raise exception 'El evento necesita un responsable'; end if;
  elsif public.is_super_admin() and new.created_by is not null and new.created_by is distinct from old.created_by then
    new.encargado := coalesce((select nullif(trim(name), '') from public.profiles where id = new.created_by),
                              (select email from auth.users where id = new.created_by), old.encargado);
  else
    new.created_by := old.created_by;
    if coalesce(trim(old.encargado), '') <> '' then new.encargado := old.encargado; end if;
  end if;
  return new;
end;
$$;

-- 1) Ver eventos: super admin todo; usuario de Eventos solo los suyos; los demás, los de sus restaurantes.
drop policy if exists costeo_eventos_select on public.costeo_eventos;
create policy costeo_eventos_select on public.costeo_eventos for select to authenticated
  using (
    public.is_super_admin()
    or (public.es_editor_eventos() and created_by = auth.uid())
    or (not public.es_editor_eventos() and public.has_location_access(restaurante_id))
  );

-- 2) Crear / editar / borrar: super admin, o el usuario de Eventos sobre SUS eventos.
drop policy if exists costeo_eventos_insert on public.costeo_eventos;
create policy costeo_eventos_insert on public.costeo_eventos for insert to authenticated
  with check (public.seguimiento_puede_editar());   -- created_by lo fija el trigger eventos_a_responsable
drop policy if exists costeo_eventos_update on public.costeo_eventos;
create policy costeo_eventos_update on public.costeo_eventos for update to authenticated
  using (public.is_super_admin() or (public.es_editor_eventos() and created_by = auth.uid()))
  with check (public.is_super_admin() or (public.es_editor_eventos() and created_by = auth.uid()));
drop policy if exists costeo_eventos_delete on public.costeo_eventos;
create policy costeo_eventos_delete on public.costeo_eventos for delete to authenticated
  using (public.is_super_admin()
         or (public.es_editor_eventos() and created_by = auth.uid() and estado is distinct from 'confirmado'));

-- Evento propio (o super admin): lo usan seguimiento, actas e historial.
create or replace function public.evento_es_mio(p_evento uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select public.is_super_admin()
      or (public.es_editor_eventos()
          and exists (select 1 from public.costeo_eventos e where e.id = p_evento and e.created_by = auth.uid()));
$$;
revoke execute on function public.evento_es_mio(uuid) from public, anon;
grant execute on function public.evento_es_mio(uuid) to authenticated, service_role;

-- 3) Seguimiento comercial: solo de mis eventos.
drop policy if exists eventos_seguimiento_ver on public.eventos_seguimiento;
create policy eventos_seguimiento_ver on public.eventos_seguimiento for select to authenticated
  using (public.evento_es_mio(evento_id));
drop policy if exists eventos_seguimiento_crear on public.eventos_seguimiento;
create policy eventos_seguimiento_crear on public.eventos_seguimiento for insert to authenticated
  with check (public.evento_es_mio(evento_id));
drop policy if exists eventos_seguimiento_editar on public.eventos_seguimiento;
create policy eventos_seguimiento_editar on public.eventos_seguimiento for update to authenticated
  using (public.evento_es_mio(evento_id)) with check (public.evento_es_mio(evento_id));
drop policy if exists eventos_seguimiento_borrar on public.eventos_seguimiento;
create policy eventos_seguimiento_borrar on public.eventos_seguimiento for delete to authenticated
  using (public.evento_es_mio(evento_id));

-- 4) Actas: el dueño del evento (o super admin) las crea y edita; el restaurante las ve si está confirmado.
drop policy if exists eventos_actas_ver on public.eventos_actas;
create policy eventos_actas_ver on public.eventos_actas for select to authenticated
  using (
    public.evento_es_mio(evento_id)
    or (not public.es_editor_eventos()
        and exists (select 1 from public.costeo_eventos e
                    where e.id = eventos_actas.evento_id and e.estado = 'confirmado'
                      and public.has_location_access(e.restaurante_id)))
  );
drop policy if exists eventos_actas_crear on public.eventos_actas;
create policy eventos_actas_crear on public.eventos_actas for insert to authenticated
  with check (public.evento_es_mio(evento_id)
              and exists (select 1 from public.costeo_eventos e where e.id = eventos_actas.evento_id and e.estado = 'confirmado'));
drop policy if exists eventos_actas_editar on public.eventos_actas;
create policy eventos_actas_editar on public.eventos_actas for update to authenticated
  using (public.evento_es_mio(evento_id)) with check (public.evento_es_mio(evento_id));
drop policy if exists eventos_actas_borrar on public.eventos_actas;
create policy eventos_actas_borrar on public.eventos_actas for delete to authenticated
  using (public.evento_es_mio(evento_id));

-- 5) Historial de cambios: lo ve quien ve el evento (el seguimiento comercial, solo el dueño o super admin).
drop policy if exists eventos_cambios_ver on public.eventos_cambios;
create policy eventos_cambios_ver on public.eventos_cambios for select to authenticated
  using (
    public.evento_es_mio(evento_id)
    or (tabla = 'costeo_eventos' and exists (select 1 from public.costeo_eventos e where e.id = eventos_cambios.evento_id))
  );

notify pgrst, 'reload schema';

-- Revisión: eventos por creador (los "sin creador" solo los ve el super admin; asígnalos si hace falta con
-- update public.costeo_eventos set created_by = '<id del usuario>' where id = '<id del evento>';)
select coalesce(nullif(trim(p.name), ''), u.email, 'SIN CREADOR') as creador, count(*) as eventos
from public.costeo_eventos e
left join public.profiles p on p.id = e.created_by
left join auth.users u on u.id = e.created_by
group by 1 order by 2 desc;
