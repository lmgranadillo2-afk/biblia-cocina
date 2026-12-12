-- Eventos SIN CREADOR → eventosgrupojunin@cantinadossantos.com (decisión de Miguel, 12 dic 2026).
-- El trigger del responsable no deja cambiar el dueño desde el editor SQL (no hay sesión), así que se apaga
-- solo durante esta actualización. No toca los eventos que ya tienen dueño. Se puede correr más de una vez.
begin;
alter table public.costeo_eventos disable trigger eventos_a_responsable;
alter table public.costeo_eventos disable trigger eventos_registrar_cambios;

update public.costeo_eventos e
set created_by = u.id,
    encargado = coalesce(nullif(trim(e.encargado), ''), nullif(trim(p.name), ''), u.email)
from auth.users u
left join public.profiles p on p.id = u.id
where lower(u.email) = 'eventosgrupojunin@cantinadossantos.com'
  and e.created_by is null;

alter table public.costeo_eventos enable trigger eventos_registrar_cambios;
alter table public.costeo_eventos enable trigger eventos_a_responsable;
commit;

-- Revisión: ya no debe salir "SIN CREADOR".
select coalesce(nullif(trim(p.name), ''), u.email, 'SIN CREADOR') as creador, count(*) as eventos
from public.costeo_eventos e
left join public.profiles p on p.id = e.created_by
left join auth.users u on u.id = e.created_by
group by 1 order by 2 desc;
