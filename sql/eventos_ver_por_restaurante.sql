-- Eventos: cada quien ve solo los eventos de los restaurantes a los que está asignado (decisión de Miguel, 25 nov 2026).
-- Ven TODOS los eventos solo el super admin y quien edita eventos (profiles.edita_seguimiento_eventos = usuario de Eventos),
-- con la función seguimiento_puede_editar() que ya existe. Antes cualquiera con acceso al punto Admin o Eventos veía todos.
-- Gerencia/Informes (política informes_ver, solo lectura) no cambia.
-- Crear, editar y borrar no cambian (ya eran solo seguimiento_puede_editar(), sql/eventos_solo_lectura.sql).
-- No borra datos. Se puede correr más de una vez.

-- 1) Leer eventos: los de mis restaurantes, o todos si soy super admin / usuario de Eventos.
drop policy if exists costeo_eventos_select on public.costeo_eventos;
create policy costeo_eventos_select on public.costeo_eventos for select to authenticated
  using (public.seguimiento_puede_editar() or public.has_location_access(restaurante_id));

-- 2) Seguimiento comercial: solo el de los eventos que la persona puede ver (y antes, acceso al punto Admin o Eventos).
drop policy if exists eventos_seguimiento_ver on public.eventos_seguimiento;
create policy eventos_seguimiento_ver on public.eventos_seguimiento for select to authenticated
  using (
    public.seguimiento_puede_editar()
    or (public.is_eventos_user()
        and exists (select 1 from public.costeo_eventos e
                    where e.id = eventos_seguimiento.evento_id and public.has_location_access(e.restaurante_id)))
  );

notify pgrst, 'reload schema';

-- Revisión: costeo_eventos_select y eventos_seguimiento_ver con las condiciones nuevas.
select tablename, policyname, cmd, qual from pg_policies
where schemaname = 'public' and tablename in ('costeo_eventos', 'eventos_seguimiento') and cmd = 'SELECT'
order by tablename, policyname;
