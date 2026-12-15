-- Usuarios por cargo (14 dic 2026), cierre: la regla vieja de user_areas dejaba que cualquier admin quitara o diera
-- áreas de su sede a CUALQUIER persona (otro director, la oficina o el chef), saltándose usuario_guardar.
-- Ahora un admin solo toca los accesos de área de sí mismo (al crear un área) y de la gente que administra
-- (líderes y auxiliares de su sede). El super admin, todo. user_locations ya era solo del super admin.
drop policy if exists "admin del punto asigna accesos de area" on public.user_areas;
drop policy if exists "accesos de area: super admin o director de su gente" on public.user_areas;
create policy "accesos de area: super admin o director de su gente" on public.user_areas for all
  using (public.is_super_admin() or exists (
    select 1 from public.areas a where a.id = user_areas.area_id and public.is_admin() and public.has_location_access(a.location_id)
      and (user_areas.user_id = auth.uid() or public.usuarios_puede_gestionar(user_areas.user_id))))
  with check (public.is_super_admin() or exists (
    select 1 from public.areas a where a.id = user_areas.area_id and public.is_admin() and public.has_location_access(a.location_id)
      and (user_areas.user_id = auth.uid() or public.usuarios_puede_gestionar(user_areas.user_id))));

select policyname, cmd from pg_policies where schemaname = 'public' and tablename = 'user_areas' order by 1;
