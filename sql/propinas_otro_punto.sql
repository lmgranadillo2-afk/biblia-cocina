-- Propinas: persona de otro punto que trabajó en este (decisión de Miguel 21 dic 2026).
-- Con el Excel del otro sistema, la app busca por cédula a quien aparece en una sucursal de este punto
-- pero es personal ACTIVO de otro punto, para contarle solo esos días. Devuelve lo mínimo (id, nombre, punto, área).
create or replace function public.propina_personal_otro_punto(p_location uuid, p_docs text[])
returns table(id uuid, nombre text, documento text, punto text, area text)
language sql stable security definer set search_path = public as $$
  select hp.id, hp.nombre, regexp_replace(coalesce(hp.documento, ''), '\D', '', 'g'), l.name, a.name
  from horario_personal hp join areas a on a.id = hp.area_id join locations l on l.id = a.location_id
  where (is_super_admin() or es_rrhh() or is_admin())
    and l.id <> p_location and hp.activo is not false and hp.fecha_retiro is null
    and regexp_replace(coalesce(hp.documento, ''), '\D', '', 'g') = any(p_docs)
    and coalesce(hp.documento, '') <> '';
$$;
revoke all on function public.propina_personal_otro_punto(uuid, text[]) from public, anon;
grant execute on function public.propina_personal_otro_punto(uuid, text[]) to authenticated;
notify pgrst, 'reload schema';
