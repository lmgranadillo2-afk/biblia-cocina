-- Producción: el director general de barras marca como ingresadas o anula (deniega) las producciones de las Barras,
-- como un admin, pero solo en áreas de Barra (15 dic 2026). Se puede correr más de una vez.
drop policy if exists "admin con acceso al area anula producciones" on public.productions;
create policy "admin con acceso al area anula producciones" on public.productions for update
  using (public.has_area_access(area_id) and (
    public.is_admin()
    or (exists (select 1 from public.profiles me where me.id = auth.uid() and me.cargo = 'barras' and coalesce(me.activo, true))
        and exists (select 1 from public.areas a where a.id = productions.area_id and a.name ilike 'barra%'))))
  with check (public.has_area_access(area_id) and (
    public.is_admin()
    or (exists (select 1 from public.profiles me where me.id = auth.uid() and me.cargo = 'barras' and coalesce(me.activo, true))
        and exists (select 1 from public.areas a where a.id = productions.area_id and a.name ilike 'barra%'))));

select policyname, cmd from pg_policies where schemaname = 'public' and tablename = 'productions' order by cmd;
