-- Nómina: reglas que definió RRHH (15 dic 2026). Se puede correr más de una vez.
-- No cambia quincenas cerradas: cada cierre guarda con qué reglas se liquidó (1 = las anteriores, 2 = las de RRHH).
-- Las que ya están cerradas quedan en 1; las que se cierren desde ahora quedan en 2.

-- Horas extra por día: las que pasen de estas horas trabajadas en el día (antes: por semana, después de 42 h).
alter table public.horario_config add column if not exists extra_desde_horas_dia numeric default 7;
update public.horario_config set extra_desde_horas_dia = 7 where extra_desde_horas_dia is null;

-- Versión de reglas de cada quincena cerrada.
do $$ begin
  if not exists (select 1 from information_schema.columns where table_schema = 'public'
                 and table_name = 'horario_quincenas_cerradas' and column_name = 'reglas') then
    alter table public.horario_quincenas_cerradas add column reglas smallint;
    update public.horario_quincenas_cerradas set reglas = 1;          -- las ya cerradas: reglas anteriores
    alter table public.horario_quincenas_cerradas alter column reglas set default 2;
    alter table public.horario_quincenas_cerradas alter column reglas set not null;
  end if;
end $$;

notify pgrst, 'reload schema';
select reglas, count(*) as quincenas_cerradas from public.horario_quincenas_cerradas group by reglas;
