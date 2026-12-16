-- Propinas por horas trabajadas (Horarios → Propinas). Se puede correr más de una vez.
-- RRHH define cada período (fechas variables) por punto, pone a mano el total de propinas, el % que se reparte,
-- los montos fijos y las personas con horas fijas por día. La bolsa se reparte por horas: trabajadas + 7 h por descanso.
-- Las propinas no son salario (Ley 1935 de 2018): no pagan salud ni pensión.

create table if not exists public.propina_periodos (
  id uuid primary key default gen_random_uuid(),
  location_id uuid not null references public.locations(id) on delete cascade,
  desde date not null,
  hasta date not null check (hasta >= desde and hasta - desde <= 62),
  total numeric(14,0) not null default 0 check (total >= 0),          -- propinas facturadas del período (a mano)
  pct numeric(5,2) not null default 90 check (pct > 0 and pct <= 100), -- % que se reparte
  fijos jsonb not null default '[]'::jsonb,                            -- [{"nombre":"Directora","valor":200000}]
  horas_fijas jsonb not null default '[]'::jsonb,                      -- [{"nombre":"Miguel Granadillo","area":"Admon","horas_dia":7}]
  ingreso_dias int not null default 15 check (ingreso_dias between 0 and 90), -- días al 50 % desde la fecha de ingreso
  estado text not null default 'abierto' check (estado in ('abierto', 'cerrado')),
  resultado jsonb,                                                     -- foto del reparto al cerrar
  creado_por text, created_at timestamptz not null default now(),
  cerrado_por text, cerrado_at timestamptz,
  unique (location_id, desde)
);

-- Marcas por persona: pierde la propina de un día (fecha) o no participa en todo el período (fecha vacía).
create table if not exists public.propina_marcas (
  id uuid primary key default gen_random_uuid(),
  periodo_id uuid not null references public.propina_periodos(id) on delete cascade,
  personal_id uuid not null references public.horario_personal(id) on delete cascade,
  fecha date,
  motivo text not null default '',
  por text, at timestamptz not null default now()
);
create unique index if not exists propina_marcas_uno on public.propina_marcas (periodo_id, personal_id, coalesce(fecha, '1900-01-01'::date));

alter table public.propina_periodos enable row level security;
alter table public.propina_marcas enable row level security;

-- Solo las maneja Recursos humanos (y el super admin).
create or replace function public.propina_puede(p_location uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select p_location is not null and (public.es_rrhh() or public.is_super_admin());
$$;
create or replace function public.propina_puede_periodo(p_periodo uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select public.propina_puede((select location_id from public.propina_periodos where id = p_periodo));
$$;

drop policy if exists propina_periodos_todo on public.propina_periodos;
create policy propina_periodos_todo on public.propina_periodos for all to authenticated
  using (public.propina_puede(location_id)) with check (public.propina_puede(location_id));
drop policy if exists propina_marcas_todo on public.propina_marcas;
create policy propina_marcas_todo on public.propina_marcas for all to authenticated
  using (public.propina_puede_periodo(periodo_id)
         and (select estado from public.propina_periodos where id = periodo_id) = 'abierto')
  with check (public.propina_puede_periodo(periodo_id)
         and (select estado from public.propina_periodos where id = periodo_id) = 'abierto');
-- Ver las marcas también cuando el período está cerrado
drop policy if exists propina_marcas_ver on public.propina_marcas;
create policy propina_marcas_ver on public.propina_marcas for select to authenticated
  using (public.propina_puede_periodo(periodo_id));

-- Un período cerrado no se cambia, salvo para reabrirlo (estado → abierto).
create or replace function public.propina_periodo_antes()
returns trigger language plpgsql as $$
begin
  if old.estado = 'cerrado' and new.estado = 'cerrado' then
    raise exception 'El período de propinas está cerrado: reábrelo para cambiarlo';
  end if;
  if new.estado = 'abierto' then new.resultado := null; new.cerrado_por := null; new.cerrado_at := null; end if;
  return new;
end $$;
drop trigger if exists propina_periodo_antes on public.propina_periodos;
create trigger propina_periodo_antes before update on public.propina_periodos for each row execute function public.propina_periodo_antes();

-- Cobros que se descuentan de la propina (se ponen a mano): CxC e Inventario.
-- A una persona (personal_id) o a toda un área (area: se reparte entre esa área según las horas).
create table if not exists public.propina_cobros (
  id uuid primary key default gen_random_uuid(),
  periodo_id uuid not null references public.propina_periodos(id) on delete cascade,
  tipo text not null check (tipo in ('cxc', 'inventario')),
  personal_id uuid references public.horario_personal(id) on delete cascade,
  area text,
  valor numeric(14,0) not null check (valor > 0),
  concepto text not null default '',
  por text, at timestamptz not null default now(),
  check ((personal_id is null) <> (area is null))
);
alter table public.propina_cobros enable row level security;
drop policy if exists propina_cobros_todo on public.propina_cobros;
create policy propina_cobros_todo on public.propina_cobros for all to authenticated
  using (public.propina_puede_periodo(periodo_id)
         and (select estado from public.propina_periodos where id = periodo_id) = 'abierto')
  with check (public.propina_puede_periodo(periodo_id)
         and (select estado from public.propina_periodos where id = periodo_id) = 'abierto');
drop policy if exists propina_cobros_ver on public.propina_cobros;
create policy propina_cobros_ver on public.propina_cobros for select to authenticated
  using (public.propina_puede_periodo(periodo_id));

-- La fecha de ingreso (para el 50 % de los primeros días) ya se cargó con la planilla; por si falta:
alter table public.horario_personal add column if not exists fecha_ingreso date;

notify pgrst, 'reload schema';
select 'Propinas lista' as listo;
