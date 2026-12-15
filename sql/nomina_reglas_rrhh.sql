-- Nómina: reglas que definió RRHH (15 dic 2026). Se puede correr más de una vez.
-- No cambia quincenas cerradas: cada cierre guarda con qué reglas se liquidó (1 = las anteriores, 2 = las de RRHH).
-- Las que ya están cerradas quedan en 1; las que se cierren desde ahora quedan en 2.
-- También: vacaciones con el promedio de lo devengado (12 meses) y salario mínimo / auxilio por año con vigencia.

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

-- Salario mínimo y auxilio de transporte por año, con fecha de vigencia (se cargan antes y se aplican solos).
create table if not exists public.nomina_valores_anio (
  vigente_desde date primary key,
  smmlv numeric not null check (smmlv > 0),
  auxilio_transporte numeric not null check (auxilio_transporte >= 0),
  cargado_por text,
  created_at timestamptz not null default now()
);
alter table public.nomina_valores_anio enable row level security;
drop policy if exists nomina_valores_anio_ver on public.nomina_valores_anio;
create policy nomina_valores_anio_ver on public.nomina_valores_anio for select to authenticated using (true);
drop policy if exists nomina_valores_anio_editar on public.nomina_valores_anio;
create policy nomina_valores_anio_editar on public.nomina_valores_anio for all to authenticated
  using (public.is_super_admin() or public.is_admin() or public.es_rrhh())
  with check (public.is_super_admin() or public.is_admin() or public.es_rrhh());
-- Los de 2026, cargados el 1 de enero (así ninguna quincena de 2026 cambia).
insert into public.nomina_valores_anio (vigente_desde, smmlv, auxilio_transporte, cargado_por, created_at)
values ('2026-01-01', 1750905, 249095, 'Valores con que se venía liquidando', '2026-01-01')
on conflict (vigente_desde) do nothing;

-- Lo devengado y las horas de cada quincena cerrada, por persona (para el promedio de vacaciones de 12 meses).
create table if not exists public.nomina_horas_quincena (
  area_id uuid not null references public.areas(id) on delete cascade,
  personal_id uuid not null,
  desde date not null,
  hasta date not null,
  min jsonb not null default '{}',
  devengado numeric,
  updated_at timestamptz not null default now(),
  primary key (area_id, personal_id, desde)
);
alter table public.nomina_horas_quincena add column if not exists devengado numeric;
alter table public.nomina_horas_quincena enable row level security;
drop policy if exists nomina_horas_quincena_todo on public.nomina_horas_quincena;
create policy nomina_horas_quincena_todo on public.nomina_horas_quincena for all to authenticated
  using (public.has_area_access(area_id) or public.es_rrhh())
  with check (public.has_area_access(area_id) or public.es_rrhh());

notify pgrst, 'reload schema';
select 'quincenas cerradas con reglas ' || reglas as que, count(*)::text as cuantas from public.horario_quincenas_cerradas group by reglas
union all select 'valores del año desde ' || vigente_desde, smmlv::text || ' / ' || auxilio_transporte::text from public.nomina_valores_anio;
