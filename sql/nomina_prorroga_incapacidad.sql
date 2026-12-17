-- Prórroga de incapacidad (decisión de Miguel, 17 dic 2026). Se puede correr más de una vez; no borra nada.
-- Una incapacidad marcada como prórroga sigue contando los días desde la primera (la anterior de la misma persona
-- terminada hasta 30 días antes): los días 1 y 2 al 100 % (empresa) no se repiten, y se llega al día 91 (50 %) y al 181 (fondo).
alter table public.horario_novedades add column if not exists prorroga boolean not null default false;

notify pgrst, 'reload schema';
select 'columna prorroga' as que, count(*)::text as valor from information_schema.columns
where table_schema = 'public' and table_name = 'horario_novedades' and column_name = 'prorroga';
