-- Producción: el líder del área (y el director general de barras, que es líder de cada Barra) ve todas las
-- producciones de su área, no solo las suyas (15 dic 2026). El auxiliar sigue viendo solo lo que registró.
-- Se puede correr más de una vez.
drop policy if exists "acceso por area ve producciones" on public.productions;
create policy "acceso por area ve producciones" on public.productions for select
  using (
    public.has_area_access(area_id) and (
      created_by = auth.uid()
      or public.is_admin()
      or exists (select 1 from public.user_areas ua
                 where ua.user_id = auth.uid() and ua.area_id = productions.area_id and ua.lider_horarios)
    )
  );

select policyname, cmd, qual from pg_policies where schemaname = 'public' and tablename = 'productions' and cmd = 'SELECT';
