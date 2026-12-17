-- Arreglos de la auditoría de nómina (17 dic 2026), antes de arrancar el 1 de enero. Se puede correr más de una vez.
-- No borra datos de nadie: cambia dos funciones, agrega una revisión al guardar marcaciones y ajusta permisos.
--   1) Rechazar una marcación quita la asistencia y las horas que salían de ella (antes se quedaban).
--   2) Marcación por cara: la base exige la foto de evidencia guardada y la distancia del reconocimiento;
--      si la distancia pasa de 0,45 queda "dudosa" aunque el equipo diga lo contrario.
--   3) Lo devengado por quincena (promedio de vacaciones) solo lo ven admin del área, RRHH y super admin;
--      se guarda con la función nomina_guardar_horas (el líder guarda horas, no pesos).
--   4) Salario mínimo y auxilio por año: solo los cambian RRHH y el super admin.

-- 1) Registro del día desde las marcaciones válidas -----------------------------------------------
create or replace function public.horario_marcaciones_a_registro(p_personal uuid, p_fecha date)
returns void language plpgsql security definer set search_path = public as $$
declare
  v_area uuid; v_tol int; v_entrada timestamptz; v_inicio timestamptz; v_min numeric := 0; v_pares int := 0; v_abierta timestamptz;
  v_tarde int; m record; v_reg record;
begin
  select area_id into v_area from public.horario_personal where id = p_personal;
  select coalesce(tolerancia_min, 5) into v_tol from public.horario_config where area_id = v_area;
  v_tol := coalesce(v_tol, 5);
  select * into v_reg from public.horario_registro_dia where personal_id = p_personal and fecha = p_fecha;
  if found and v_reg.cerrado then return; end if;
  for m in select tipo, at from public.horario_marcaciones
           where personal_id = p_personal and fecha_turno = p_fecha and estado = 'valida' order by at loop
    if m.tipo = 'entrada' then
      if v_entrada is null then v_entrada := m.at; end if;
      v_abierta := m.at;
    elsif v_abierta is not null then
      v_min := v_min + extract(epoch from (m.at - v_abierta)) / 60; v_abierta := null; v_pares := v_pares + 1;
    end if;
  end loop;
  -- Sin ninguna entrada válida (p. ej. el líder rechazó la marcación): se quita la asistencia que venía de las marcaciones.
  if v_entrada is null then
    delete from public.horario_registro_dia
    where personal_id = p_personal and fecha = p_fecha and not cerrado and asistio;
    return;
  end if;
  select (p_fecha + (a.tramos->0->>'desde')::time) at time zone 'America/Bogota' into v_inicio
  from public.horario_asignaciones a join public.horario_semanas s on s.id = a.semana_id
  where a.personal_id = p_personal and s.lunes + (a.dia - 1) = p_fecha and a.tipo <> 'descanso' and jsonb_array_length(a.tramos) > 0
  limit 1;
  v_tarde := case when v_inicio is not null then greatest(0, floor(extract(epoch from (v_entrada - v_inicio)) / 60))::int else 0 end;
  insert into public.horario_registro_dia (area_id, personal_id, fecha, estado, asistio, minutos_tarde, horas_reales, extra)
  values (v_area, p_personal, p_fecha, case when v_tarde > v_tol then 'tarde' else 'asistio' end, true,
          case when v_tarde > v_tol then v_tarde end,
          case when v_pares > 0 then round(v_min / 60 * 2) / 2 end,
          v_inicio is null)
  on conflict (personal_id, fecha) do update set
    estado = excluded.estado, asistio = true, minutos_tarde = excluded.minutos_tarde,
    -- Las horas salen siempre de las marcaciones válidas: si se rechazó la salida, quedan sin horas (antes quedaban las viejas).
    horas_reales = excluded.horas_reales
  where not horario_registro_dia.cerrado;
end;
$$;
revoke execute on function public.horario_marcaciones_a_registro(uuid, date) from public, anon;

-- 2) Evidencia obligatoria en la marcación por cara ----------------------------------------------
-- Corre entre horario_marcacion_antes y horario_marcacion_geo (los disparadores BEFORE van en orden alfabético).
create or replace function public.horario_marcacion_evidencia()
returns trigger language plpgsql security definer set search_path = public, storage as $$
begin
  if coalesce(current_setting('horario.servidor', true), '') = '1' or coalesce(new.manual, false) then return new; end if;
  if new.foto_path is null or new.foto_path not like new.area_id::text || '/%'
     or not exists (select 1 from storage.objects o where o.bucket_id = 'horario-marcaciones' and o.name = new.foto_path) then
    raise exception 'No se guardó la foto de la marcación. Intenta de nuevo.';
  end if;
  if new.distancia is null then raise exception 'Marcación sin reconocimiento facial. Intenta de nuevo.'; end if;
  if new.distancia > 0.45 then new.dudosa := true; end if;
  return new;
end;
$$;
revoke execute on function public.horario_marcacion_evidencia() from public, anon;
drop trigger if exists horario_marcacion_evidencia on public.horario_marcaciones;
create trigger horario_marcacion_evidencia before insert on public.horario_marcaciones
  for each row execute function public.horario_marcacion_evidencia();

-- 3) Lo devengado por quincena: solo admin del área, RRHH y super admin ---------------------------
drop policy if exists nomina_horas_quincena_todo on public.nomina_horas_quincena;
drop policy if exists nomina_horas_quincena_ver on public.nomina_horas_quincena;
create policy nomina_horas_quincena_ver on public.nomina_horas_quincena for select to authenticated
  using (((public.is_admin() or public.is_super_admin()) and public.has_area_access(area_id)) or public.es_rrhh());
-- Nadie escribe la tabla directo: se guarda con esta función.
create or replace function public.nomina_guardar_horas(p_area uuid, p_desde date, p_hasta date, p_filas jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare
  v_pesos boolean := ((public.is_admin() or public.is_super_admin()) and public.has_area_access(p_area)) or public.es_rrhh();
  f jsonb;
begin
  if not (public.horario_puede_editar(p_area) or v_pesos) then raise exception 'Sin permiso para guardar la nómina de esta área'; end if;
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
revoke execute on function public.nomina_guardar_horas(uuid, date, date, jsonb) from public, anon;
grant execute on function public.nomina_guardar_horas(uuid, date, date, jsonb) to authenticated, service_role;

-- 4) Salario mínimo y auxilio: solo RRHH y super admin los cambian (los ve cualquiera con sesión) ---
drop policy if exists nomina_valores_anio_editar on public.nomina_valores_anio;
create policy nomina_valores_anio_editar on public.nomina_valores_anio for all to authenticated
  using (public.is_super_admin() or public.es_rrhh())
  with check (public.is_super_admin() or public.es_rrhh());

notify pgrst, 'reload schema';
select 'disparador de evidencia' as que, count(*)::text as valor from pg_trigger where tgname = 'horario_marcacion_evidencia'
union all select 'políticas de nomina_horas_quincena', string_agg(policyname, ', ') from pg_policies where tablename = 'nomina_horas_quincena';
