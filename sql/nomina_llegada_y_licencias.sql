-- Decisiones de Miguel (17 dic 2026). Se puede correr más de una vez.
--   1) Llegar antes NO se paga: las horas cuentan desde la hora del horario. Si entra antes de un tramo del turno
--      (también al volver del descanso de un turno partido), se cuenta desde que empieza ese tramo.
--      Quedarse después de la hora sí sigue contando, como antes.
--   2) Novedades nuevas: licencias de maternidad, paternidad y luto, y suspensión (no se paga ni suma horas).
--   3) Recalcula el registro de los turnos NO cerrados de los últimos 45 días con la regla nueva (los cerrados no se tocan).
--      Si en alguno de esos días todas las marcaciones de una persona están rechazadas, su registro se quita (arreglo anterior).

-- 1) Registro del día desde las marcaciones válidas, sin contar la llegada temprana -------------------
create or replace function public.horario_marcaciones_a_registro(p_personal uuid, p_fecha date)
returns void language plpgsql security definer set search_path = public as $$
declare
  v_area uuid; v_tol int; v_entrada timestamptz; v_inicio timestamptz; v_min numeric := 0; v_pares int := 0; v_abierta timestamptz;
  v_tarde int; m record; v_reg record;
  v_tr jsonb; v_t jsonb; v_primero time; v_s timestamptz; v_e timestamptz; v_starts timestamptz[] := '{}'; v_ends timestamptz[] := '{}';
  v_desde timestamptz; v_prox timestamptz; v_dentro boolean;
begin
  select area_id into v_area from public.horario_personal where id = p_personal;
  select coalesce(tolerancia_min, 5) into v_tol from public.horario_config where area_id = v_area;
  v_tol := coalesce(v_tol, 5);
  select * into v_reg from public.horario_registro_dia where personal_id = p_personal and fecha = p_fecha;
  if found and v_reg.cerrado then return; end if;
  -- Tramos del horario de ese día (hora de Colombia; un tramo que empieza después de medianoche es del día siguiente)
  select a.tramos into v_tr
  from public.horario_asignaciones a join public.horario_semanas s on s.id = a.semana_id
  where a.personal_id = p_personal and s.lunes + (a.dia - 1) = p_fecha and a.tipo <> 'descanso' and jsonb_array_length(a.tramos) > 0
  limit 1;
  if v_tr is not null then
    for v_t in select * from jsonb_array_elements(v_tr) loop
      begin
        if v_primero is null then v_primero := (v_t->>'desde')::time; end if;
        v_s := (p_fecha + (v_t->>'desde')::time) at time zone 'America/Bogota';
        if (v_t->>'desde')::time < v_primero then v_s := v_s + interval '1 day'; end if;
        v_e := (p_fecha + (v_t->>'hasta')::time) at time zone 'America/Bogota';
        while v_e <= v_s loop v_e := v_e + interval '1 day'; end loop;
        v_starts := v_starts || v_s; v_ends := v_ends || v_e;
      exception when others then null; end;
    end loop;
    if array_length(v_starts, 1) > 0 then v_inicio := v_starts[1]; end if;
  end if;
  -- Horas: suma de pares entrada → salida. Una entrada antes de un tramo (y fuera de otro) cuenta desde que empieza el tramo.
  for m in select tipo, at from public.horario_marcaciones
           where personal_id = p_personal and fecha_turno = p_fecha and estado = 'valida' order by at loop
    if m.tipo = 'entrada' then
      if v_entrada is null then v_entrada := m.at; end if;
      v_abierta := m.at;
    elsif v_abierta is not null then
      v_desde := v_abierta;
      if array_length(v_starts, 1) > 0 then
        v_dentro := exists (select 1 from generate_subscripts(v_starts, 1) i where v_abierta >= v_starts[i] and v_abierta < v_ends[i]);
        if not v_dentro then
          v_prox := (select min(x) from unnest(v_starts) x where x > v_abierta);
          if v_prox is not null and v_prox < m.at then v_desde := v_prox; end if;
        end if;
      end if;
      v_min := v_min + greatest(0, extract(epoch from (m.at - v_desde)) / 60); v_abierta := null; v_pares := v_pares + 1;
    end if;
  end loop;
  if v_entrada is null then
    delete from public.horario_registro_dia
    where personal_id = p_personal and fecha = p_fecha and not cerrado and asistio;
    return;
  end if;
  v_tarde := case when v_inicio is not null then greatest(0, floor(extract(epoch from (v_entrada - v_inicio)) / 60))::int else 0 end;
  insert into public.horario_registro_dia (area_id, personal_id, fecha, estado, asistio, minutos_tarde, horas_reales, extra)
  values (v_area, p_personal, p_fecha, case when v_tarde > v_tol then 'tarde' else 'asistio' end, true,
          case when v_tarde > v_tol then v_tarde end,
          case when v_pares > 0 then round(v_min / 60 * 2) / 2 end,
          v_inicio is null)
  on conflict (personal_id, fecha) do update set
    estado = excluded.estado, asistio = true, minutos_tarde = excluded.minutos_tarde,
    horas_reales = excluded.horas_reales
  where not horario_registro_dia.cerrado;
end;
$$;
revoke execute on function public.horario_marcaciones_a_registro(uuid, date) from public, anon;

-- 2) Licencias de maternidad, paternidad y luto ---------------------------------------------------------
alter table public.horario_novedades drop constraint if exists horario_novedades_tipo_check;
alter table public.horario_novedades add constraint horario_novedades_tipo_check
  check (tipo in ('incapacidad', 'vacaciones', 'permiso', 'calamidad', 'compensatorio', 'maternidad', 'paternidad', 'luto', 'suspension', 'vacante', 'retardo'));

-- 3) Recalcular los turnos no cerrados de los últimos 45 días ------------------------------------------
do $$
declare d record; n int := 0;
begin
  for d in select distinct m.personal_id, m.fecha_turno from public.horario_marcaciones m
           where m.fecha_turno >= (now() at time zone 'America/Bogota')::date - 45
             and not exists (select 1 from public.horario_registro_dia r where r.personal_id = m.personal_id and r.fecha = m.fecha_turno and r.cerrado)
  loop
    perform public.horario_marcaciones_a_registro(d.personal_id, d.fecha_turno); n := n + 1;
  end loop;
  raise notice 'Turnos recalculados: %', n;
end $$;

notify pgrst, 'reload schema';
select 'regla de tipos de novedad' as que, pg_get_constraintdef(oid) as valor from pg_constraint where conname = 'horario_novedades_tipo_check';
