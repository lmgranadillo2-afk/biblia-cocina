-- Cargar horas desde Excel (decisiones de Miguel 21 dic 2026).
-- Mientras no todo el grupo marca con la cara, Recursos humanos (o el super admin) sube el Excel del otro sistema
-- ("Detalle de Tiempos": entrada y salida por día; "Novedades": licencias no remuneradas).
-- Cada día entra como marcación manual (entrada y salida con su hora) y la app calcula todo con sus reglas:
-- tarde con la tolerancia, llegar antes no se paga, nocturnas, festivos y extras por semana. El turno queda cerrado.
-- Reglas: manda la marcación que ya exista (cara o del líder); no se toca una quincena cerrada ni con nómina aprobada;
-- no se carga un día con novedad (incapacidad, vacaciones...); un día sin turno o de descanso solo se carga si RRHH
-- lo marca (crea la casilla como "otro horario"). Cargar de nuevo el mismo día reemplaza lo que cargó el Excel antes.
-- p_probar = true no guarda nada: devuelve lo que pasaría (horas, minutos tarde) para la vista previa.
-- Solo crea funciones; no borra datos.

create or replace function public.horario_importar(p_filas jsonb, p_probar boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  f jsonb; v_res jsonb := '[]'::jsonb; v_out jsonb;
  v_pid uuid; v_area uuid; v_fecha date; v_desde date; v_hasta date; v_ent timestamptz; v_sal timestamptz; v_par jsonb; v_pares jsonb; v_ents timestamptz[]; v_sals timestamptz[]; v_tr jsonb; v_i int;
  v_lunes date; v_dia int; v_sem uuid; v_asig record; v_reg record; v_tipo text; v_estado text; v_crear boolean;
  v_nombre text := coalesce(public.nombre_usuario_actual(), 'RRHH'); v_marca text;
  v_horas numeric; v_tarde int; v_est_reg text; v_hoy date := (now() at time zone 'America/Bogota')::date;
begin
  if not (public.es_rrhh() or public.is_super_admin()) then
    raise exception 'Solo Recursos humanos o el super admin pueden cargar horas desde Excel';
  end if;
  v_marca := 'Excel · ' || v_nombre;
  for f in select * from jsonb_array_elements(coalesce(p_filas, '[]'::jsonb)) loop
    v_out := jsonb_build_object('k', f->'k');
    v_pid := nullif(f->>'personal_id', '')::uuid;
    v_area := null;
    select area_id into v_area from public.horario_personal where id = v_pid;
    if v_area is null then
      v_res := v_res || (v_out || jsonb_build_object('estado', 'no', 'detalle', 'Persona no encontrada en la app')); continue;
    end if;

    -- ---------- Licencia no remunerada → permiso sin pago ----------
    if f->>'tipo' = 'lnr' then
      v_desde := (f->>'desde')::date; v_hasta := coalesce((f->>'hasta')::date, v_desde);
      if v_hasta < v_desde then v_hasta := v_desde; end if;
      if public.horario_bloqueado_persona(v_area, v_pid, v_desde, v_hasta)
         or exists (select 1 from generate_series(v_desde, v_hasta, interval '1 day') g(d) where public.nomina_aprobada(v_area, g.d::date)) then
        v_res := v_res || (v_out || jsonb_build_object('estado', 'no', 'detalle', 'Quincena cerrada o nómina aprobada')); continue;
      end if;
      if exists (select 1 from public.horario_novedades n where n.personal_id = v_pid and n.tipo = 'permiso' and n.remunerado = false
                 and n.desde = v_desde and n.hasta = v_hasta) then
        v_res := v_res || (v_out || jsonb_build_object('estado', 'ya', 'detalle', 'Ya estaba cargada')); continue;
      end if;
      select n.tipo into v_tipo from public.horario_novedades n
      where n.personal_id = v_pid and n.tipo <> 'retardo' and n.desde <= v_hasta and n.hasta >= v_desde limit 1;
      if found then
        v_res := v_res || (v_out || jsonb_build_object('estado', 'no', 'detalle', 'Ya tiene otra novedad esos días (' || v_tipo || ')')); continue;
      end if;
      if not p_probar then
        insert into public.horario_novedades (area_id, personal_id, tipo, desde, hasta, nota, creado_por, remunerado)
        values (v_area, v_pid, 'permiso', v_desde, v_hasta, 'Licencia no remunerada (cargada desde Excel)', v_nombre, false);
      end if;
      v_res := v_res || (v_out || jsonb_build_object('estado', 'ok', 'detalle', 'Permiso sin pago', 'dias', v_hasta - v_desde + 1));
      continue;
    end if;

    -- ---------- Día trabajado: entrada y salida ----------
    v_fecha := (f->>'fecha')::date;
    v_crear := coalesce((f->>'crear')::boolean, false);
    if v_fecha > v_hoy then
      v_res := v_res || (v_out || jsonb_build_object('estado', 'no', 'detalle', 'Ese día todavía no llega')); continue;
    end if;
    if public.horario_bloqueado_persona(v_area, v_pid, v_fecha, v_fecha) or public.nomina_aprobada(v_area, v_fecha) then
      v_res := v_res || (v_out || jsonb_build_object('estado', 'no', 'detalle', 'Quincena cerrada o nómina aprobada')); continue;
    end if;
    if exists (select 1 from public.horario_marcaciones m where m.personal_id = v_pid and m.fecha_turno = v_fecha and m.estado = 'valida'
               and not (m.manual and coalesce(m.marcado_por, '') like 'Excel%')) then
      v_res := v_res || (v_out || jsonb_build_object('estado', 'no', 'detalle', 'Ya marcó en la app ese día: manda la marcación')); continue;
    end if;
    select n.tipo into v_tipo from public.horario_novedades n
    where n.personal_id = v_pid and n.tipo <> 'retardo' and v_fecha between n.desde and n.hasta limit 1;
    if found then
      v_res := v_res || (v_out || jsonb_build_object('estado', 'no', 'detalle', 'Tiene novedad ese día (' || v_tipo || ')')); continue;
    end if;
    -- Pares entrada → salida del día (un turno partido trae dos). Cada salida antes de su entrada es del día siguiente;
    -- un par que empieza antes que el anterior también (ej. 6 p. m. a 11 p. m. y luego 12:30 a. m. a 2 a. m.).
    v_pares := coalesce(f->'pares', jsonb_build_array(jsonb_build_array(f->>'entrada', f->>'salida')));
    v_ents := '{}'; v_sals := '{}'; v_tr := '[]'::jsonb; v_tipo := null;
    begin
      for v_par in select * from jsonb_array_elements(v_pares) loop
        v_ent := (v_fecha + (v_par->>0)::time) at time zone 'America/Bogota';
        if array_length(v_sals, 1) > 0 then
          while v_ent < v_sals[array_length(v_sals, 1)] loop v_ent := v_ent + interval '1 day'; end loop;
        end if;
        v_sal := (v_fecha + (v_par->>1)::time) at time zone 'America/Bogota';
        while v_sal <= v_ent loop v_sal := v_sal + interval '1 day'; end loop;
        if v_sal - v_ent > interval '20 hours' then v_tipo := 'Más de 20 horas entre una entrada y su salida'; end if;
        v_ents := v_ents || v_ent; v_sals := v_sals || v_sal;
        v_tr := v_tr || jsonb_build_object('desde', to_char(v_ent at time zone 'America/Bogota', 'HH24:MI'), 'hasta', to_char(v_sal at time zone 'America/Bogota', 'HH24:MI'));
      end loop;
    exception when others then v_tipo := 'Hora de entrada o salida no válida';
    end;
    if v_tipo is null and coalesce(array_length(v_ents, 1), 0) = 0 then v_tipo := 'Sin horas'; end if;
    if v_tipo is null and v_sals[array_length(v_sals, 1)] - v_ents[1] > interval '24 hours' then v_tipo := 'El día pasa de 24 horas'; end if;
    if v_tipo is not null then
      v_res := v_res || (v_out || jsonb_build_object('estado', 'no', 'detalle', v_tipo)); continue;
    end if;

    v_dia := extract(isodow from v_fecha)::int; v_lunes := v_fecha - (v_dia - 1);
    v_sem := null;
    select id into v_sem from public.horario_semanas where area_id = v_area and lunes = v_lunes;
    select a.* into v_asig from public.horario_asignaciones a where a.semana_id = v_sem and a.personal_id = v_pid and a.dia = v_dia;
    v_estado := case when v_asig.id is null then 'sin_turno' when v_asig.tipo = 'descanso' then 'descanso' else 'turno' end;
    if v_estado <> 'turno' and not v_crear and not p_probar then
      v_res := v_res || (v_out || jsonb_build_object('estado', 'saltado', 'detalle', 'Sin turno ese día: no se marcó para cargar')); continue;
    end if;

    v_horas := null; v_tarde := null; v_est_reg := null;
    begin
      -- Reabre el registro de ese día (si el Excel ya lo había cargado o el líder lo cerró sin marcación).
      update public.horario_registro_dia set cerrado = false where personal_id = v_pid and fecha = v_fecha and cerrado;
      -- Lo que cargó el Excel antes para ese día se reemplaza.
      update public.horario_marcaciones set estado = 'rechazada', revisada_por = v_marca, revisada_at = now()
      where personal_id = v_pid and fecha_turno = v_fecha and estado = 'valida' and manual and coalesce(marcado_por, '') like 'Excel%';
      if v_estado <> 'turno' then
        if v_sem is null then
          insert into public.horario_semanas (area_id, lunes, estado) values (v_area, v_lunes, 'borrador') returning id into v_sem;
        end if;
        insert into public.horario_asignaciones (semana_id, personal_id, dia, tipo, turno_id, codigo, horas, tramos)
        values (v_sem, v_pid, v_dia, 'otro', null, coalesce(nullif(f->>'codigo', ''), 'Excel'),
                least(24, round((select sum(extract(epoch from (v_sals[i] - v_ents[i]))) / 3600 from generate_subscripts(v_ents, 1) i)::numeric, 2)),
                v_tr)
        on conflict (semana_id, personal_id, dia) do update
          set tipo = 'otro', turno_id = null, codigo = excluded.codigo, horas = excluded.horas, tramos = excluded.tramos;
      end if;
      perform set_config('horario.servidor', '1', true);
      for v_i in 1 .. array_length(v_ents, 1) loop
        insert into public.horario_marcaciones (area_id, personal_id, tipo, at, fecha_turno, automatica, dudosa, manual, marcado_por, estado)
        values (v_area, v_pid, 'entrada', v_ents[v_i], v_fecha, false, false, true, v_marca, 'valida'),
               (v_area, v_pid, 'salida', v_sals[v_i], v_fecha, false, false, true, v_marca, 'valida');
      end loop;
      perform set_config('horario.servidor', '', true);
      select * into v_reg from public.horario_registro_dia where personal_id = v_pid and fecha = v_fecha;
      if not found then raise exception 'No se pudo calcular el registro del día'; end if;
      v_horas := v_reg.horas_reales; v_tarde := v_reg.minutos_tarde; v_est_reg := v_reg.estado;
      update public.horario_registro_dia
      set cerrado = true, cerrado_por = v_marca, cerrado_at = now(),
          nota = coalesce(nullif(f->>'nota', ''), nota)
      where id = v_reg.id;
      delete from public.horario_novedades
      where personal_id = v_pid and tipo = 'retardo' and desde = v_fecha and nota like '%(Excel)' and v_est_reg is distinct from 'tarde';
      insert into public.horario_novedades (area_id, personal_id, tipo, desde, hasta, nota, creado_por)
      select v_area, v_pid, 'retardo', v_fecha, v_fecha, 'Llegó ' || coalesce(v_tarde::text, '?') || ' min tarde (Excel)', v_nombre
      where v_est_reg = 'tarde'
        and not exists (select 1 from public.horario_novedades n where n.personal_id = v_pid and n.tipo = 'retardo' and n.desde = v_fecha);
      perform public.horario_actualizar_dia(v_area, v_fecha, v_marca);
      if p_probar then raise exception using errcode = 'P0901', message = 'solo prueba'; end if;
      v_res := v_res || (v_out || jsonb_build_object('estado', 'ok', 'turno', v_estado, 'horas', v_horas, 'tarde', v_tarde, 'reg', v_est_reg));
    exception
      when sqlstate 'P0901' then
        perform set_config('horario.servidor', '', true);
        v_res := v_res || (v_out || jsonb_build_object('estado', case when v_estado = 'turno' then 'ok' else v_estado end,
                                                       'turno', v_estado, 'horas', v_horas, 'tarde', v_tarde, 'reg', v_est_reg));
      when others then
        perform set_config('horario.servidor', '', true);
        v_res := v_res || (v_out || jsonb_build_object('estado', 'no', 'detalle', regexp_replace(sqlerrm, '^TOPE_HORAS:\s*', 'Pasa su tope de horas: ')));
    end;
  end loop;
  return v_res;
end;
$$;

revoke all on function public.horario_importar(jsonb, boolean) from public, anon;
grant execute on function public.horario_importar(jsonb, boolean) to authenticated;

-- Para reconocer a las personas por cédula: RRHH y super admin ya leen horario_personal (horario_puede_leer).
notify pgrst, 'reload schema';
