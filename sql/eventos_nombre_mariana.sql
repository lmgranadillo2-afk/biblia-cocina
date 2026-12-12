-- Nombre de la cuenta eventosgrupojunin: Mariana Ramírez (decisión de Miguel, 12 dic 2026),
-- y responsable de sus eventos que hoy dicen el correo. No pasa por el historial (es un dato que faltaba).
begin;
update public.profiles p set name = 'Mariana Ramírez'
from auth.users u
where u.id = p.id and lower(u.email) = 'eventosgrupojunin@cantinadossantos.com';

alter table public.costeo_eventos disable trigger eventos_a_responsable;
alter table public.costeo_eventos disable trigger eventos_registrar_cambios;
update public.costeo_eventos e set encargado = 'Mariana Ramírez'
from auth.users u
where u.id = e.created_by and lower(u.email) = 'eventosgrupojunin@cantinadossantos.com'
  and (coalesce(trim(e.encargado), '') = '' or lower(trim(e.encargado)) = 'eventosgrupojunin@cantinadossantos.com');
alter table public.costeo_eventos enable trigger eventos_registrar_cambios;
alter table public.costeo_eventos enable trigger eventos_a_responsable;
commit;

-- Revisión: responsables de los eventos de esa cuenta.
select e.encargado, count(*) from public.costeo_eventos e join auth.users u on u.id = e.created_by
where lower(u.email) = 'eventosgrupojunin@cantinadossantos.com' group by 1 order by 2 desc;
