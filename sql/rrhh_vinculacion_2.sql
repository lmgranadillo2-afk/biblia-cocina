-- Vinculación de candidatos, versión 2 (14 dic 2026). Se puede correr más de una vez.
-- Revisión documento por documento (aprobar o pedir corrección con motivo), celular y cargo del candidato,
-- plazo de 3 días, descartar, referencias verificadas, historial y "Crear como empleado" (pasa a Horarios).
alter table public.rrhh_solicitudes add column if not exists celular text;
alter table public.rrhh_solicitudes add column if not exists cargo text;
alter table public.rrhh_solicitudes add column if not exists personal_id uuid references public.horario_personal(id) on delete set null;
alter table public.rrhh_solicitudes alter column expira_at set default (now() + interval '3 days');
do $$ declare c text; begin
  for c in select conname from pg_constraint where conrelid = 'public.rrhh_solicitudes'::regclass and contype = 'c'
           and pg_get_constraintdef(oid) ilike '%estado %' and pg_get_constraintdef(oid) not ilike '%estado_civil%' loop
    execute format('alter table public.rrhh_solicitudes drop constraint %I', c);
  end loop;
  alter table public.rrhh_solicitudes add constraint rrhh_solicitudes_estado_chk check (estado in ('pendiente', 'completo', 'revisado', 'descartado'));
end $$;

alter table public.rrhh_documentos add column if not exists estado text not null default 'subido';
alter table public.rrhh_documentos add column if not exists motivo text;
alter table public.rrhh_documentos add column if not exists revisado_por text;
alter table public.rrhh_documentos add column if not exists revisado_at timestamptz;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'rrhh_documentos_estado_chk') then
    alter table public.rrhh_documentos add constraint rrhh_documentos_estado_chk check (estado in ('subido', 'aprobado', 'corregir'));
  end if;
end $$;

alter table public.rrhh_referencias add column if not exists verificada boolean not null default false;

-- Historial de cada candidato (lo escriben RRHH desde la app y la función del enlace).
create table if not exists public.rrhh_historial (
  id uuid primary key default gen_random_uuid(),
  solicitud_id uuid not null references public.rrhh_solicitudes(id) on delete cascade,
  texto text not null,
  por text,
  at timestamptz not null default now()
);
create index if not exists rrhh_historial_sol_idx on public.rrhh_historial(solicitud_id, at desc);
alter table public.rrhh_historial enable row level security;
drop policy if exists rrhh_historial_rw on public.rrhh_historial;
create policy rrhh_historial_rw on public.rrhh_historial for all using (public.is_admin() or public.es_rrhh()) with check (public.is_admin() or public.es_rrhh());

-- Crear como empleado: pasa a Horarios (personal del área) con nombre, cargo y cédula. RRHH no edita Horarios,
-- por eso va por esta función, que revisa el permiso.
create or replace function public.rrhh_crear_empleado(p_solicitud uuid, p_area uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare s public.rrhh_solicitudes; v_id uuid; v_nombre text; v_doc boolean;
begin
  if not (public.is_admin() or public.is_super_admin() or public.es_rrhh()) then raise exception 'Solo Recursos humanos o un admin'; end if;
  select * into s from public.rrhh_solicitudes where id = p_solicitud;
  if not found then raise exception 'Candidato no encontrado'; end if;
  if s.estado <> 'revisado' then raise exception 'Primero aprueba la vinculación'; end if;
  if s.personal_id is not null then return s.personal_id; end if;
  if not exists (select 1 from public.areas where id = p_area) then raise exception 'Área no encontrada'; end if;
  v_nombre := trim(s.nombre_candidato);
  if exists (select 1 from public.horario_personal where area_id = p_area and nombre = v_nombre) then
    v_nombre := v_nombre || ' (' || coalesce(right(regexp_replace(coalesce(s.cedula_candidato, ''), '\D', '', 'g'), 4), 'nuevo') || ')';
  end if;
  insert into public.horario_personal (area_id, nombre, cargo, activo, orden)
  values (p_area, v_nombre, s.cargo, true, 999) returning id into v_id;
  v_doc := exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'horario_personal' and column_name = 'documento');
  if v_doc and s.cedula_candidato is not null then
    execute 'update public.horario_personal set documento = $1 where id = $2' using regexp_replace(s.cedula_candidato, '\D', '', 'g'), v_id;
  end if;
  update public.rrhh_solicitudes set personal_id = v_id where id = p_solicitud;
  insert into public.rrhh_historial (solicitud_id, texto, por)
  values (p_solicitud, 'Creado como empleado en Horarios', (select coalesce(nullif(trim(name), ''), email) from public.profiles where id = auth.uid()));
  return v_id;
end $$;
revoke execute on function public.rrhh_crear_empleado(uuid, uuid) from public, anon;
grant execute on function public.rrhh_crear_empleado(uuid, uuid) to authenticated;

notify pgrst, 'reload schema';
select estado, count(*) from public.rrhh_solicitudes group by 1;
