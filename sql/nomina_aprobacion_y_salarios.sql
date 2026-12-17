-- Nómina aprobada (foto congelada) y salarios con fecha. Decisiones de Miguel (17 dic 2026). Se puede correr más de una vez.
-- No borra nada: crea tablas nuevas, copia los salarios actuales al historial (vigentes desde el 1 de enero de 2026)
-- y agrega candados. Correr DESPUÉS de sql/nomina_arreglos_enero_1.sql.
--   · Salarios: cada cambio con "vigente desde" (solo día 1 o 16). Cada quincena usa el vigente en su primer día.
--   · Aprobar nómina: solo RRHH y super admin, con la quincena ya cerrada por el líder. Guarda la foto de cada persona
--     (horas, días, salario, porcentajes, colilla y neto). Desde ahí todo sale de la foto y no cambia.
--   · Anular la aprobación: con motivo; la foto anterior queda guardada como anulada (no se borra).
--   · Con la nómina aprobada no se puede reabrir la quincena, habilitar turnos ni cambiar otros pagos y descuentos.

-- 1) Salarios con fecha ----------------------------------------------------------------------------
create table if not exists public.nomina_salarios (
  id uuid primary key default gen_random_uuid(),
  personal_id uuid not null references public.horario_personal(id) on delete cascade,
  area_id uuid not null references public.areas(id) on delete cascade,
  salario numeric(12,0) not null check (salario > 0),
  vigente_desde date not null check (extract(day from vigente_desde) in (1, 16)),
  cargado_por text,
  created_at timestamptz not null default now(),
  unique (personal_id, vigente_desde)
);
create index if not exists nomina_salarios_area_idx on public.nomina_salarios (area_id, vigente_desde);
alter table public.nomina_salarios enable row level security;
drop policy if exists nomina_salarios_ver on public.nomina_salarios;
create policy nomina_salarios_ver on public.nomina_salarios for select to authenticated
  using (((public.is_admin() or public.is_super_admin()) and public.has_area_access(area_id)) or public.es_rrhh());
-- Nadie escribe directo: se usa nomina_salario_guardar / nomina_salario_quitar / nomina_subir_minimo.

-- Los salarios de hoy pasan al historial como vigentes desde el 1 de enero de 2026.
insert into public.nomina_salarios (personal_id, area_id, salario, vigente_desde, cargado_por, created_at)
select s.personal_id, s.area_id, s.salario, '2026-01-01', 'Salario que estaba cargado', '2026-01-01'
from public.horario_salarios s where s.salario > 0
on conflict (personal_id, vigente_desde) do nothing;

create or replace function public.nomina_puede_salarios(p_area uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select ((public.is_admin() or public.is_super_admin()) and public.has_area_access(p_area)) or public.es_rrhh();
$$;
revoke execute on function public.nomina_puede_salarios(uuid) from public, anon;
grant execute on function public.nomina_puede_salarios(uuid) to authenticated, service_role;

-- Deja horario_salarios (lo usan informes viejos) con el salario vigente hoy.
create or replace function public.nomina_salario_sincronizar(p_personal uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v record;
begin
  select * into v from public.nomina_salarios
  where personal_id = p_personal and vigente_desde <= (now() at time zone 'America/Bogota')::date
  order by vigente_desde desc limit 1;
  if v.id is null then return; end if;
  insert into public.horario_salarios (personal_id, area_id, salario, actualizado_por, updated_at)
  values (v.personal_id, v.area_id, v.salario, v.cargado_por, now())
  on conflict (personal_id) do update set salario = excluded.salario, actualizado_por = excluded.actualizado_por, updated_at = now();
end;
$$;
revoke execute on function public.nomina_salario_sincronizar(uuid) from public, anon, authenticated;

create or replace function public.nomina_salario_guardar(p_personal uuid, p_salario numeric, p_desde date)
returns void language plpgsql security definer set search_path = public as $$
declare v_area uuid;
begin
  select area_id into v_area from public.horario_personal where id = p_personal;
  if v_area is null then raise exception 'No encontré a esa persona'; end if;
  if not public.nomina_puede_salarios(v_area) then raise exception 'Solo admin, Recursos humanos o super admin cambian salarios'; end if;
  if p_desde is null or extract(day from p_desde) not in (1, 16) then raise exception 'El salario nuevo arranca el 1 o el 16 de un mes'; end if;
  if coalesce(p_salario, 0) <= 0 then raise exception 'Escribe el salario en pesos'; end if;
  if exists (select 1 from public.nomina_aprobaciones a where a.area_id = v_area and a.estado = 'aprobada' and a.desde >= p_desde) then
    raise exception 'Hay nómina aprobada desde esa fecha: el salario nuevo debe arrancar después de la última quincena aprobada';
  end if;
  insert into public.nomina_salarios (personal_id, area_id, salario, vigente_desde, cargado_por)
  values (p_personal, v_area, round(p_salario), p_desde, public.nombre_usuario_actual())
  on conflict (personal_id, vigente_desde) do update set salario = excluded.salario, cargado_por = excluded.cargado_por, created_at = now();
  perform public.nomina_salario_sincronizar(p_personal);
end;
$$;

create or replace function public.nomina_salario_quitar(p_personal uuid, p_desde date)
returns void language plpgsql security definer set search_path = public as $$
declare v_area uuid;
begin
  select area_id into v_area from public.horario_personal where id = p_personal;
  if v_area is null or not public.nomina_puede_salarios(v_area) then raise exception 'Sin permiso'; end if;
  if exists (select 1 from public.nomina_aprobaciones a where a.area_id = v_area and a.estado = 'aprobada' and a.hasta >= p_desde) then
    raise exception 'Ese salario ya se usó en una nómina aprobada: no se puede quitar';
  end if;
  delete from public.nomina_salarios where personal_id = p_personal and vigente_desde = p_desde;
  perform public.nomina_salario_sincronizar(p_personal);
end;
$$;

-- Subir al nuevo mínimo a quienes ganan el mínimo anterior. p_aplicar = false solo muestra la lista.
create or replace function public.nomina_subir_minimo(p_desde date, p_aplicar boolean)
returns table (punto text, area text, nombre text, salario_actual numeric, salario_nuevo numeric)
language plpgsql security definer set search_path = public as $$
declare v_nuevo numeric; v_ant numeric; f record;
begin
  if not (public.is_super_admin() or public.es_rrhh()) then raise exception 'Solo Recursos humanos o super admin'; end if;
  select smmlv into v_nuevo from public.nomina_valores_anio where vigente_desde = p_desde;
  if v_nuevo is null then raise exception 'Primero carga el salario mínimo vigente desde %', p_desde; end if;
  select smmlv into v_ant from public.nomina_valores_anio where vigente_desde < p_desde order by vigente_desde desc limit 1;
  if v_ant is null then raise exception 'No hay un salario mínimo anterior para comparar'; end if;
  for f in
    select l.name::text as punto, a.name::text as area, p.id, p.nombre::text as nombre, s.salario
    from public.horario_personal p join public.areas a on a.id = p.area_id join public.locations l on l.id = a.location_id
    join lateral (select x.salario from public.nomina_salarios x where x.personal_id = p.id and x.vigente_desde < p_desde
                  order by x.vigente_desde desc limit 1) s on true
    where p.activo and s.salario = v_ant
      and not exists (select 1 from public.nomina_salarios y where y.personal_id = p.id and y.vigente_desde >= p_desde)
    order by 1, 2, 4
  loop
    punto := f.punto; area := f.area; nombre := f.nombre; salario_actual := f.salario; salario_nuevo := v_nuevo;
    if p_aplicar then
      insert into public.nomina_salarios (personal_id, area_id, salario, vigente_desde, cargado_por)
      select f.id, hp.area_id, v_nuevo, p_desde, public.nombre_usuario_actual() || ' (nuevo mínimo)' from public.horario_personal hp where hp.id = f.id
      on conflict (personal_id, vigente_desde) do nothing;
      perform public.nomina_salario_sincronizar(f.id);
    end if;
    return next;
  end loop;
end;
$$;

-- 2) Nómina aprobada ---------------------------------------------------------------------------------
create table if not exists public.nomina_aprobaciones (
  id uuid primary key default gen_random_uuid(),
  area_id uuid not null references public.areas(id) on delete cascade,
  desde date not null,
  hasta date not null,
  estado text not null default 'aprobada' check (estado in ('aprobada', 'anulada')),
  resumen jsonb not null default '{}'::jsonb,   -- personas, total neto, parámetros usados
  aprobada_por text, aprobada_at timestamptz not null default now(),
  anulada_por text, anulada_at timestamptz, motivo_anulacion text
);
create unique index if not exists nomina_aprobaciones_una on public.nomina_aprobaciones (area_id, desde) where estado = 'aprobada';
create table if not exists public.nomina_colillas (
  aprobacion_id uuid not null references public.nomina_aprobaciones(id) on delete cascade,
  personal_id uuid not null references public.horario_personal(id) on delete cascade,
  area_id uuid not null references public.areas(id) on delete cascade,
  desde date not null,
  datos jsonb not null,                          -- horas, días, novedades, detalle por día y la liquidación (cada línea)
  neto numeric(14,0),
  devengado_vac numeric(14,0),                   -- lo que cuenta para el promedio de vacaciones
  primary key (aprobacion_id, personal_id)
);
alter table public.nomina_aprobaciones enable row level security;
alter table public.nomina_colillas enable row level security;
drop policy if exists nomina_aprobaciones_ver on public.nomina_aprobaciones;
create policy nomina_aprobaciones_ver on public.nomina_aprobaciones for select to authenticated
  using (public.nomina_puede_salarios(area_id));
drop policy if exists nomina_colillas_ver on public.nomina_colillas;
create policy nomina_colillas_ver on public.nomina_colillas for select to authenticated
  using (public.nomina_puede_salarios(area_id));

create or replace function public.nomina_aprobada(p_area uuid, p_fecha date)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.nomina_aprobaciones a where a.area_id = p_area and a.estado = 'aprobada' and p_fecha between a.desde and a.hasta);
$$;
revoke execute on function public.nomina_aprobada(uuid, date) from public, anon;
grant execute on function public.nomina_aprobada(uuid, date) to authenticated, service_role;

create or replace function public.nomina_aprobar(p_area uuid, p_desde date, p_hasta date, p_resumen jsonb, p_colillas jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid; c jsonb;
begin
  if not (public.is_super_admin() or public.es_rrhh()) then raise exception 'Solo Recursos humanos o super admin aprueban la nómina'; end if;
  if not exists (select 1 from public.horario_quincenas_cerradas q where q.area_id = p_area and q.desde = p_desde and q.hasta = p_hasta) then
    raise exception 'El líder todavía no ha cerrado esta quincena';
  end if;
  if exists (select 1 from public.nomina_aprobaciones where area_id = p_area and desde = p_desde and estado = 'aprobada') then
    raise exception 'Esta nómina ya está aprobada';
  end if;
  if jsonb_array_length(coalesce(p_colillas, '[]'::jsonb)) = 0 then raise exception 'No hay personas para aprobar'; end if;
  insert into public.nomina_aprobaciones (area_id, desde, hasta, resumen, aprobada_por)
  values (p_area, p_desde, p_hasta, coalesce(p_resumen, '{}'::jsonb), public.nombre_usuario_actual()) returning id into v_id;
  for c in select * from jsonb_array_elements(p_colillas) loop
    if not exists (select 1 from public.horario_personal where id = (c->>'personal_id')::uuid and area_id = p_area) then continue; end if;
    insert into public.nomina_colillas (aprobacion_id, personal_id, area_id, desde, datos, neto, devengado_vac)
    values (v_id, (c->>'personal_id')::uuid, p_area, p_desde, c->'datos', (c->>'neto')::numeric, (c->>'devengado_vac')::numeric);
    -- El promedio de vacaciones toma lo aprobado.
    insert into public.nomina_horas_quincena (area_id, personal_id, desde, hasta, min, devengado, updated_at)
    values (p_area, (c->>'personal_id')::uuid, p_desde, p_hasta, coalesce(c->'datos'->'r'->'min', '{}'::jsonb), (c->>'devengado_vac')::numeric, now())
    on conflict (area_id, personal_id, desde) do update set min = excluded.min, devengado = excluded.devengado, hasta = excluded.hasta, updated_at = now();
  end loop;
  return v_id;
end;
$$;

create or replace function public.nomina_anular(p_area uuid, p_desde date, p_motivo text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not (public.is_super_admin() or public.es_rrhh()) then raise exception 'Solo Recursos humanos o super admin anulan una aprobación'; end if;
  if coalesce(trim(p_motivo), '') = '' then raise exception 'Escribe el motivo'; end if;
  update public.nomina_aprobaciones set estado = 'anulada', anulada_por = public.nombre_usuario_actual(), anulada_at = now(), motivo_anulacion = trim(p_motivo)
  where area_id = p_area and desde = p_desde and estado = 'aprobada';
  if not found then raise exception 'Esa nómina no está aprobada'; end if;
end;
$$;

-- Con nómina aprobada: lo devengado guardado no se pisa al abrir la pre-nómina.
create or replace function public.nomina_guardar_horas(p_area uuid, p_desde date, p_hasta date, p_filas jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare
  v_pesos boolean := public.nomina_puede_salarios(p_area);
  f jsonb;
begin
  if not (public.horario_puede_editar(p_area) or v_pesos) then raise exception 'Sin permiso para guardar la nómina de esta área'; end if;
  if exists (select 1 from public.nomina_aprobaciones where area_id = p_area and desde = p_desde and estado = 'aprobada') then return; end if;
  for f in select * from jsonb_array_elements(coalesce(p_filas, '[]'::jsonb)) loop
    if not exists (select 1 from public.horario_personal where id = (f->>'personal_id')::uuid and area_id = p_area) then continue; end if;
    insert into public.nomina_horas_quincena (area_id, personal_id, desde, hasta, min, devengado, updated_at)
    values (p_area, (f->>'personal_id')::uuid, p_desde, p_hasta, coalesce(f->'min', '{}'::jsonb),
            case when v_pesos then (f->>'devengado')::numeric end, now())
    on conflict (area_id, personal_id, desde) do update set
      hasta = excluded.hasta, min = excluded.min, updated_at = now(),
      devengado = case when v_pesos and f ? 'devengado' then excluded.devengado else nomina_horas_quincena.devengado end;
  end loop;
end;
$$;

-- Candados: con nómina aprobada no se reabre la quincena ni se habilitan turnos.
create or replace function public.nomina_candado_quincena()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from public.nomina_aprobaciones a where a.area_id = old.area_id and a.desde = old.desde and a.estado = 'aprobada') then
    raise exception 'La nómina de esta quincena ya está aprobada: Recursos humanos debe anular la aprobación antes de reabrir';
  end if;
  return old;
end;
$$;
drop trigger if exists nomina_candado_quincena on public.horario_quincenas_cerradas;
create trigger nomina_candado_quincena before delete on public.horario_quincenas_cerradas
  for each row execute function public.nomina_candado_quincena();

create or replace function public.nomina_candado_habilitar()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if public.nomina_aprobada(new.area_id, new.fecha) then
    raise exception 'La nómina de ese día ya está aprobada: Recursos humanos debe anular la aprobación antes de corregir';
  end if;
  return new;
end;
$$;
drop trigger if exists nomina_candado_habilitar on public.horario_turnos_habilitados;
create trigger nomina_candado_habilitar before insert or update on public.horario_turnos_habilitados
  for each row execute function public.nomina_candado_habilitar();

-- Otros pagos y descuentos: no se cambian con la nómina aprobada.
drop policy if exists nomina_ajustes_todo on public.nomina_ajustes;
drop policy if exists nomina_ajustes_ver on public.nomina_ajustes;
drop policy if exists nomina_ajustes_crear on public.nomina_ajustes;
drop policy if exists nomina_ajustes_borrar on public.nomina_ajustes;
drop policy if exists nomina_ajustes_editar on public.nomina_ajustes;
create policy nomina_ajustes_ver on public.nomina_ajustes for select to authenticated
  using (((public.is_admin() or public.is_super_admin()) and public.has_area_access(area_id)) or public.es_rrhh());
create policy nomina_ajustes_crear on public.nomina_ajustes for insert to authenticated
  with check ((((public.is_admin() or public.is_super_admin()) and public.has_area_access(area_id)) or public.es_rrhh())
              and not public.nomina_aprobada(area_id, desde));
create policy nomina_ajustes_editar on public.nomina_ajustes for update to authenticated
  using ((((public.is_admin() or public.is_super_admin()) and public.has_area_access(area_id)) or public.es_rrhh())
         and not public.nomina_aprobada(area_id, desde))
  with check ((((public.is_admin() or public.is_super_admin()) and public.has_area_access(area_id)) or public.es_rrhh())
              and not public.nomina_aprobada(area_id, desde));
create policy nomina_ajustes_borrar on public.nomina_ajustes for delete to authenticated
  using ((((public.is_admin() or public.is_super_admin()) and public.has_area_access(area_id)) or public.es_rrhh())
         and not public.nomina_aprobada(area_id, desde));

-- Permisos de las funciones
revoke execute on function public.nomina_salario_guardar(uuid, numeric, date) from public, anon;
revoke execute on function public.nomina_salario_quitar(uuid, date) from public, anon;
revoke execute on function public.nomina_subir_minimo(date, boolean) from public, anon;
revoke execute on function public.nomina_aprobar(uuid, date, date, jsonb, jsonb) from public, anon;
revoke execute on function public.nomina_anular(uuid, date, text) from public, anon;
revoke execute on function public.nomina_guardar_horas(uuid, date, date, jsonb) from public, anon;
grant execute on function public.nomina_salario_guardar(uuid, numeric, date) to authenticated, service_role;
grant execute on function public.nomina_salario_quitar(uuid, date) to authenticated, service_role;
grant execute on function public.nomina_subir_minimo(date, boolean) to authenticated, service_role;
grant execute on function public.nomina_aprobar(uuid, date, date, jsonb, jsonb) to authenticated, service_role;
grant execute on function public.nomina_anular(uuid, date, text) to authenticated, service_role;
grant execute on function public.nomina_guardar_horas(uuid, date, date, jsonb) to authenticated, service_role;

notify pgrst, 'reload schema';
select 'salarios en el historial' as que, count(*)::text as valor from public.nomina_salarios
union all select 'salarios cargados hoy (horario_salarios)', count(*)::text from public.horario_salarios where salario > 0
union all select 'nóminas aprobadas', count(*)::text from public.nomina_aprobaciones where estado = 'aprobada';
