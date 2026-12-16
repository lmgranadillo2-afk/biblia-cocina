-- Liquidaciones definitivas y vacaciones (Horarios → Liquidaciones). Solo Recursos humanos y super admin.
-- Guarda una foto de cada documento generado (para volver a imprimirlo). Se puede correr varias veces.

create table if not exists public.nomina_liquidaciones (
  id uuid primary key default gen_random_uuid(),
  area_id uuid not null references public.areas(id) on delete cascade,
  personal_id uuid references public.horario_personal(id) on delete set null,
  nombre text not null,
  tipo text not null check (tipo in ('definitiva', 'vacaciones')),
  fecha date not null,
  total numeric(14,0) not null default 0,
  datos jsonb not null default '{}'::jsonb,
  creado_por text,
  created_at timestamptz not null default now()
);
create index if not exists nomina_liquidaciones_area on public.nomina_liquidaciones (area_id, created_at desc);

alter table public.nomina_liquidaciones enable row level security;
drop policy if exists nomina_liquidaciones_ver on public.nomina_liquidaciones;
drop policy if exists nomina_liquidaciones_crear on public.nomina_liquidaciones;
drop policy if exists nomina_liquidaciones_borrar on public.nomina_liquidaciones;
create policy nomina_liquidaciones_ver on public.nomina_liquidaciones for select to authenticated
  using (public.es_rrhh() or public.is_super_admin());
create policy nomina_liquidaciones_crear on public.nomina_liquidaciones for insert to authenticated
  with check (public.es_rrhh() or public.is_super_admin());
create policy nomina_liquidaciones_borrar on public.nomina_liquidaciones for delete to authenticated
  using (public.es_rrhh() or public.is_super_admin());

-- Fecha de retiro de la persona (se llena al guardar una liquidación definitiva).
alter table public.horario_personal add column if not exists fecha_retiro date;
alter table public.horario_personal add column if not exists fecha_ingreso date;

select 'nomina_liquidaciones lista' as resultado;
