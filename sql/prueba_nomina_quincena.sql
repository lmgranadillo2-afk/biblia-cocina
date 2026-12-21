-- QUINCENA DE PRUEBA para mostrar el módulo de Horarios y Nómina (decisión de Miguel, 21 dic 2026).
-- Crea el punto "PRUEBA Nómina" con el área "Cocina (prueba)" y 12 personas INVENTADAS (ningún dato real), con la
-- quincena del 16 al 30 de noviembre de 2026 (el lunes 16 es festivo). Cada persona muestra una situación:
--   Ana: normal, trabaja el festivo, comisión         Bruno: llega tarde 2 veces, llega antes (no se paga), se queda después
--   Carla: falta un día, marcación dudosa revisada (21) y otra sin revisar (29)    Diego: turno nocturno + horas extra, descuento de préstamo
--   Elena: incapacidad de 5 días (sin soporte)        Fabián: vacaciones una semana
--   Gloria: permiso con pago y permiso sin pago       Héctor: suspensión de 2 días
--   Isabel: licencia de luto 3 días                   Julia: sabatina con tope de 36 h; RRHH le autorizó 42 h una semana
--   Kevin: líder con salario fijo y bono mensual      Laura: entra a trabajar el 23 (a mitad de quincena)
-- Quedan cerrados los turnos hasta el 28; el 29 y el 30 quedan abiertos para practicar el cierre. La quincena NO queda
-- cerrada ni aprobada. Se puede correr más de una vez: si el punto ya existe, no hace nada.
do $$
declare
  v_loc uuid; v_area uuid; v_cal uuid; v_fria uuid; v_stw uuid;
  t record; v_tur jsonb := '{}'::jsonb; v_pid jsonb := '{}'::jsonb; v_sem jsonb := '{}'::jsonb;
  p record; w record; d int; v_cod text; v_f date; v_tr jsonb; v_x jsonb; v_ini timestamptz; v_fin timestamptz; v_prim time;
  v_lunes date[] := array['2026-11-16','2026-11-23','2026-11-30']::date[];
begin
  if exists (select 1 from public.locations where slug = 'prueba-nomina') then
    raise notice 'El punto PRUEBA Nómina ya existe: no se cambió nada.'; return;
  end if;
  perform set_config('horario.servidor', '1', true);

  insert into public.locations (slug, name, color_accent, color_accent_2, activo)
  values ('prueba-nomina', 'PRUEBA Nómina', '#5b6b7a', '#8a99a8', true) returning id into v_loc;
  insert into public.areas (location_id, name, modules) values (v_loc, 'Cocina (prueba)', '["horarios"]'::jsonb) returning id into v_area;

  insert into public.horario_config (area_id, jornada_max, dias_sin_descanso, nocturno_desde, nocturno_hasta, recargo_nocturno, extra_diurna,
    extra_nocturna, recargo_dominical, recargo_festivo, horas_mes, nota_dominical, tolerancia_min, descanso_todos, cierre_minimo, smmlv,
    auxilio_transporte, salud_pct, pension_pct, incapacidad_pct, extra_desde_horas_dia, avisos_activos)
  values (v_area, 42, '{}', '19:00', '06:00', 35, 25, 75, 0, 90, 210,
    'Domingo como día ordinario: jornada flexible pactada (Art. 161 lit. d CST).', 5, '{}', 0, 1750905, 249095, 4, 4, 66.67, 7, false);

  insert into public.horario_estaciones (area_id, nombre, color, minimo_por_dia, orden) values (v_area, 'Caliente', 1, '{1,1,1,1,1,1,1}', 1) returning id into v_cal;
  insert into public.horario_estaciones (area_id, nombre, color, minimo_por_dia, orden) values (v_area, 'Fría', 4, '{1,1,1,1,1,1,1}', 2) returning id into v_fria;
  insert into public.horario_estaciones (area_id, nombre, color, minimo_por_dia, orden) values (v_area, 'Steward', 6, '{1,1,1,1,1,1,1}', 3) returning id into v_stw;

  -- Turnos: M mañana, T tarde (cierre, 3 h nocturnas), P partido, N nocturno, L líder (10 h)
  for t in select * from (values
      ('M', '7-2',     7, true,  false, '[{"desde":"07:00","hasta":"14:00"}]', 1),
      ('T', '3-10',    7, false, true,  '[{"desde":"15:00","hasta":"22:00"}]', 2),
      ('P', '11-3 6-9',7, true,  false, '[{"desde":"11:00","hasta":"15:00"},{"desde":"18:00","hasta":"21:00"}]', 3),
      ('N', '5-12',    7, false, true,  '[{"desde":"17:00","hasta":"00:00"}]', 4),
      ('L', '8-6',    10, true,  false, '[{"desde":"08:00","hasta":"18:00"}]', 5)) x(k, cod, h, m, c, tr, o) loop
    insert into public.horario_turnos (area_id, codigo, horas, cubre_manana, cubre_cierre, orden, tramos)
    values (v_area, t.cod, t.h, t.m, t.c, t.o, t.tr::jsonb) returning jsonb_build_object('id', id, 'cod', codigo, 'h', horas, 'm', cubre_manana, 'c', cubre_cierre, 'tr', tramos) into v_x;
    v_tur := v_tur || jsonb_build_object(t.k, v_x);
  end loop;

  -- Personas (descanso_dia 1 = lunes … 7 = domingo). Horario por semana: 7 letras (lun→dom); D = descanso, - = vacío.
  create temp table if not exists _prueba_p (k text, nombre text, cargo text, est text, descanso int, salario numeric, fijo boolean,
    tope numeric, ingreso date, s1 text, s2 text, s3 text, orden int) on commit drop;
  truncate _prueba_p;
  insert into _prueba_p values
    ('ana',   'Ana Martínez',  'Cocinera',               'cal', 7, 1750905, false, null, '2025-03-01', 'MMMMMMD', 'MMMMMMD', 'MMMMMMD', 1),
    ('bruno', 'Bruno Gómez',   'Cocinero',               'cal', 1, 1900000, false, null, '2024-08-15', 'DTTTTTT', 'DTTTTTT', 'DTTTTTT', 2),
    ('carla', 'Carla Ruiz',    'Auxiliar de cocina',     'fria',2, 1750905, false, null, '2025-06-01', 'MDMMMMM', 'MDMMMMM', 'MDMMMMM', 3),
    ('diego', 'Diego Torres',  'Cocinero nocturno',      'cal', 3, 2000000, false, null, '2023-11-01', 'NNDNNNN', 'NNDNNNN', 'NNDNNNN', 4),
    ('elena', 'Elena Castro',  'Auxiliar de cocina',     'fria',4, 1750905, false, null, '2025-01-10', 'PPPDPPP', 'PPPDPPP', 'PPPDPPP', 5),
    ('fabian','Fabián Rojas',  'Steward',                'stw', 5, 1750905, false, null, '2024-02-01', 'TTTTDTT', 'TTTTDTT', 'TTTTDTT', 6),
    ('gloria','Gloria Vargas', 'Steward',                'stw', 6, 1750905, false, null, '2025-09-01', 'MMMMMDM', 'MMMMMDM', 'MMMMMDM', 7),
    ('hector','Héctor Díaz',   'Cocinero',               'cal', 7, 1850000, false, null, '2024-05-20', 'TTTTTTD', 'TTTTTTD', 'TTTTTTD', 8),
    ('isabel','Isabel Mora',   'Auxiliar de cocina',     'fria',1, 1750905, false, null, '2025-04-01', 'DMMMMMM', 'DMMMMMM', 'DMMMMMM', 9),
    ('julia', 'Julia Ríos',    'Auxiliar sabatina',      'stw', 1, 1750905, false, 36,   '2026-02-01', 'D-PPPPP', 'DPPPPPP', 'D---PPP', 10),
    ('kevin', 'Kevin Herrera', 'Jefe de cocina (líder)', 'cal', 7, 3500000, true,  null, '2022-01-10', 'LLLLLMD', 'LLLLLMD', 'LLLLLMD', 11),
    ('laura', 'Laura Peña',    'Auxiliar de cocina',     'fria',3, 1750905, false, null, '2026-11-23', '-------', 'MMDMMMM', 'MMDMMMM', 12);

  for p in select * from _prueba_p order by orden loop
    insert into public.horario_personal (area_id, nombre, estacion_id, cargo, descanso_dia, activo, orden, salario_fijo, fecha_ingreso, horas_max_semana)
    values (v_area, p.nombre, case p.est when 'cal' then v_cal when 'fria' then v_fria else v_stw end, p.cargo, p.descanso, true, p.orden, p.fijo, p.ingreso, p.tope)
    returning jsonb_build_object(p.k, id) into v_x;
    v_pid := v_pid || v_x;
    insert into public.nomina_salarios (personal_id, area_id, salario, vigente_desde, cargado_por) values ((v_x->>p.k)::uuid, v_area, p.salario, '2026-11-01', 'Prueba');
    insert into public.horario_salarios (personal_id, area_id, salario, actualizado_por) values ((v_x->>p.k)::uuid, v_area, p.salario, 'Prueba');
  end loop;

  -- Bono mensual NO salarial del líder (se paga en la quincena del 16 al fin de mes)
  insert into public.nomina_bonos (personal_id, area_id, bono, vigente_desde, cargado_por) values ((v_pid->>'kevin')::uuid, v_area, 300000, '2026-11-01', 'Prueba');
  -- RRHH autoriza a la sabatina 42 h la semana del 23 (cubre las vacaciones de Fabián)
  insert into public.horario_tope_autorizaciones (personal_id, area_id, lunes, horas_max, motivo, autorizado_por)
  values ((v_pid->>'julia')::uuid, v_area, '2026-11-23', 42, 'Cubre las vacaciones de Fabián', 'Recursos humanos (prueba)');

  -- Semanas publicadas y casillas
  for d in 1..3 loop
    insert into public.horario_semanas (area_id, lunes, estado, publicada_por, publicada_at)
    values (v_area, v_lunes[d], 'publicada', 'Líder (prueba)', v_lunes[d] - 3) returning jsonb_build_object(d::text, id) into v_x;
    v_sem := v_sem || v_x;
  end loop;
  for p in select * from _prueba_p order by orden loop
    for w in select i, case i when 1 then p.s1 when 2 then p.s2 else p.s3 end s from generate_series(1, 3) i loop
      for d in 1..7 loop
        v_cod := substr(w.s, d, 1);
        if v_cod = '-' then continue; end if;
        if v_cod = 'D' then
          insert into public.horario_asignaciones (semana_id, personal_id, dia, tipo, horas, cubre_manana, cubre_cierre, tramos)
          values ((v_sem->>w.i::text)::uuid, (v_pid->>p.k)::uuid, d, 'descanso', 0, false, false, '[]');
        else
          v_x := v_tur->v_cod;
          insert into public.horario_asignaciones (semana_id, personal_id, dia, tipo, turno_id, codigo, horas, cubre_manana, cubre_cierre, tramos)
          values ((v_sem->>w.i::text)::uuid, (v_pid->>p.k)::uuid, d, 'turno', (v_x->>'id')::uuid, v_x->>'cod', (v_x->>'h')::numeric,
                  (v_x->>'m')::boolean, (v_x->>'c')::boolean, v_x->'tr');
        end if;
      end loop;
    end loop;
  end loop;

  -- Novedades
  insert into public.horario_novedades (area_id, personal_id, tipo, desde, hasta, nota, creado_por, origen, remunerado) values
    (v_area, (v_pid->>'elena')::uuid,  'incapacidad', '2026-11-18', '2026-11-22', 'Gripe fuerte. Falta pedir el soporte de la EPS.', 'Líder (prueba)', 'general', null),
    (v_area, (v_pid->>'fabian')::uuid, 'vacaciones',  '2026-11-23', '2026-11-29', 'Vacaciones programadas', 'Líder (prueba)', null, null),
    (v_area, (v_pid->>'gloria')::uuid, 'permiso',     '2026-11-19', '2026-11-19', 'Cita médica (con pago)', 'Líder (prueba)', null, true),
    (v_area, (v_pid->>'gloria')::uuid, 'permiso',     '2026-11-26', '2026-11-26', 'Diligencia personal (sin pago)', 'Líder (prueba)', null, false),
    (v_area, (v_pid->>'hector')::uuid, 'suspension',  '2026-11-24', '2026-11-25', 'Suspensión disciplinaria por llegadas tarde repetidas', 'Líder (prueba)', null, null),
    (v_area, (v_pid->>'isabel')::uuid, 'luto',        '2026-11-18', '2026-11-20', 'Fallecimiento de un familiar', 'Líder (prueba)', null, null);

  -- Marcaciones de cada día trabajado del 16 al 30 (una entrada y una salida por tramo), con las situaciones de cada persona
  for p in select * from _prueba_p order by orden loop
    for w in select i, case i when 1 then p.s1 when 2 then p.s2 else p.s3 end s from generate_series(1, 3) i loop
      for d in 1..7 loop
        v_f := v_lunes[w.i] + (d - 1);
        v_cod := substr(w.s, d, 1);
        if v_f > '2026-11-30' or v_cod in ('D', '-') then continue; end if;
        if exists (select 1 from public.horario_novedades n where n.personal_id = (v_pid->>p.k)::uuid and v_f between n.desde and n.hasta) then continue; end if;
        if p.k = 'carla' and v_f = '2026-11-19' then continue; end if;  -- falta sin aviso
        v_tr := (v_tur->v_cod)->'tr'; v_prim := null;
        for v_x in select * from jsonb_array_elements(v_tr) loop
          if v_prim is null then v_prim := (v_x->>'desde')::time; end if;
          v_ini := (v_f + (v_x->>'desde')::time) at time zone 'America/Bogota';
          v_fin := (v_f + (v_x->>'hasta')::time) at time zone 'America/Bogota';
          if v_fin <= v_ini then v_fin := v_fin + interval '1 day'; end if;
          -- situaciones
          if p.k = 'bruno' and v_f = '2026-11-18' then v_ini := v_ini + interval '20 minutes'; end if;  -- tarde 20 min
          if p.k = 'bruno' and v_f = '2026-11-25' then v_ini := v_ini + interval '12 minutes'; end if;  -- tarde 12 min
          if p.k = 'bruno' and v_f = '2026-11-20' then v_ini := v_ini - interval '30 minutes'; end if;  -- llegó antes: no se paga
          if p.k = 'bruno' and v_f = '2026-11-27' then v_fin := v_fin + interval '30 minutes'; end if;  -- se quedó media hora más
          if p.k = 'ana' and v_f = '2026-11-24' then v_ini := v_ini + interval '3 minutes'; end if;     -- 3 min: dentro de la tolerancia
          if p.k = 'diego' and v_f in ('2026-11-27', '2026-11-28') then v_fin := v_fin + interval '2 hours'; end if;  -- extra nocturna
          if p.k = 'diego' and v_f = '2026-11-21' then v_fin := v_fin + interval '1 hour'; end if;
          if p.k = 'kevin' then v_fin := v_fin + interval '30 minutes'; end if;  -- líder: se queda, pero es salario fijo
          insert into public.horario_marcaciones (area_id, personal_id, tipo, at, fecha_turno, manual, estado, marcado_por, distancia, dudosa, revisada_por, revisada_at)
          values (v_area, (v_pid->>p.k)::uuid, 'entrada', v_ini, v_f, false, 'valida', 'Marcación (prueba)',
            case when p.k = 'carla' and v_f in ('2026-11-21', '2026-11-29') then 0.51 else 0.32 end,
            p.k = 'carla' and v_f in ('2026-11-21', '2026-11-29'),
            case when p.k = 'carla' and v_f = '2026-11-21' then 'Líder (prueba)' end,
            case when p.k = 'carla' and v_f = '2026-11-21' then v_ini + interval '2 hours' end);
          insert into public.horario_marcaciones (area_id, personal_id, tipo, at, fecha_turno, manual, estado, marcado_por, distancia, dudosa)
          values (v_area, (v_pid->>p.k)::uuid, 'salida', v_fin, v_f, false, 'valida', 'Marcación (prueba)', 0.33, false);
        end loop;
      end loop;
    end loop;
  end loop;

  -- La falta de Carla
  insert into public.horario_registro_dia (area_id, personal_id, fecha, estado, asistio, nota)
  values (v_area, (v_pid->>'carla')::uuid, '2026-11-19', 'falto', false, 'No vino ni avisó');

  -- Turnos cerrados hasta el 28 (el 29 y el 30 quedan para practicar el cierre)
  update public.horario_registro_dia set cerrado = true, cerrado_por = 'Líder (prueba)', cerrado_at = fecha + 1
  where area_id = v_area and fecha <= '2026-11-28';
  insert into public.horario_dias_cerrados (area_id, fecha, cerrado_por, cerrado_at)
  select v_area, f::date, 'Líder (prueba)', f + interval '1 day' from generate_series('2026-11-16'::date, '2026-11-28'::date, interval '1 day') f;

  -- Otros pagos y descuentos
  insert into public.nomina_ajustes (area_id, personal_id, desde, tipo, concepto, valor, salarial, creado_por) values
    (v_area, (v_pid->>'diego')::uuid, '2026-11-16', 'deduccion', 'Préstamo (cuota 1 de 3)', 100000, false, 'Prueba'),
    (v_area, (v_pid->>'ana')::uuid,   '2026-11-16', 'devengado', 'Comisión por evento del 21', 80000, true, 'Prueba');

  -- Ficha de RRHH de ejemplo (datos inventados)
  insert into public.rrhh_fichas (personal_id, nombre_completo, tipo_documento, fecha_nacimiento, genero, rh, estado_civil, hijos, celular, eps, fondo_pension, riesgo_arl, banco, notas)
  values ((v_pid->>'ana')::uuid, 'Ana María Martínez (persona inventada)', 'CC', '1996-04-12', 'Femenino', 'O+', 'Soltera', 1, '3000000000', 'EPS de prueba', 'Fondo de prueba', 'Riesgo 1', 'Banco de prueba', 'Ficha de ejemplo para la capacitación');

  raise notice 'Listo: punto PRUEBA Nómina creado.';
end $$;

notify pgrst, 'reload schema';
select 'personas' as que, count(*)::text as valor from public.horario_personal p join public.areas a on a.id = p.area_id join public.locations l on l.id = a.location_id where l.slug = 'prueba-nomina'
union all select 'marcaciones', count(*)::text from public.horario_marcaciones m join public.areas a on a.id = m.area_id join public.locations l on l.id = a.location_id where l.slug = 'prueba-nomina'
union all select 'registro del día', count(*)::text from public.horario_registro_dia r join public.areas a on a.id = r.area_id join public.locations l on l.id = a.location_id where l.slug = 'prueba-nomina'
union all select 'turnos cerrados', count(*)::text from public.horario_registro_dia r join public.areas a on a.id = r.area_id join public.locations l on l.id = a.location_id where l.slug = 'prueba-nomina' and r.cerrado
union all select 'novedades', count(*)::text from public.horario_novedades n join public.areas a on a.id = n.area_id join public.locations l on l.id = a.location_id where l.slug = 'prueba-nomina';
