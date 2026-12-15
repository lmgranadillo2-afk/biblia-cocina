-- Colilla de pago (14 dic 2026). Se puede correr más de una vez.
-- 1) Parámetros de la liquidación por área (editables en Pre-nómina → Parámetros). Valores 2026: confírmalos con el contador.
alter table public.horario_config
  add column if not exists smmlv numeric(12,0) not null default 1750905,
  add column if not exists auxilio_transporte numeric(12,0) not null default 249095,
  add column if not exists salud_pct numeric(5,2) not null default 4,
  add column if not exists pension_pct numeric(5,2) not null default 4,
  add column if not exists incapacidad_pct numeric(5,2) not null default 66.67;
-- 2) Cédula de cada persona (sale en la colilla).
alter table public.horario_personal add column if not exists documento text;
-- 3) Origen de la incapacidad: general (EPS, 66,67 %) o laboral (ARL, 100 %).
alter table public.horario_novedades add column if not exists origen text;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'horario_novedades_origen_chk') then
    alter table public.horario_novedades add constraint horario_novedades_origen_chk check (origen is null or origen in ('general', 'laboral'));
  end if;
end $$;
-- 4) Otros pagos y descuentos de la quincena (bonos, anticipos, préstamos…). Mismas reglas que los salarios.
create table if not exists public.nomina_ajustes (
  id uuid primary key default gen_random_uuid(),
  area_id uuid not null references public.areas(id) on delete cascade,
  personal_id uuid not null references public.horario_personal(id) on delete cascade,
  desde date not null,                                   -- primer día de la quincena
  tipo text not null check (tipo in ('devengado', 'deduccion')),
  concepto text not null check (length(trim(concepto)) between 1 and 120),
  valor numeric(12,0) not null check (valor > 0),
  salarial boolean not null default true,                -- un pago salarial suma para salud y pensión
  creado_por text,
  created_at timestamptz not null default now()
);
create index if not exists nomina_ajustes_quincena_idx on public.nomina_ajustes(area_id, desde);
alter table public.nomina_ajustes enable row level security;
drop policy if exists nomina_ajustes_todo on public.nomina_ajustes;
create policy nomina_ajustes_todo on public.nomina_ajustes for all to authenticated
  using (((public.is_admin() or public.is_super_admin()) and public.has_area_access(area_id)) or public.es_rrhh())
  with check (((public.is_admin() or public.is_super_admin()) and public.has_area_access(area_id)) or public.es_rrhh());

notify pgrst, 'reload schema';
select 'Colilla lista' as estado;
