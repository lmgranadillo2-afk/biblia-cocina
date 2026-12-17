-- Revisión antes de arrancar con la nómina en la app. Solo LEE: no cambia nada.
-- Cada fila es algo por completar. Si no sale ninguna fila, todo está listo.
with per as (select l.name as punto, a.name as area, a.id as area_id, l.id as location_id
             from public.areas a join public.locations l on l.id = a.location_id),
con_personal as (select distinct area_id from public.horario_personal where activo)
select * from (
  -- Personas activas sin salario: no les sale liquidación ni colilla
  select 1 as orden, 'Persona sin salario' as problema, per.punto, per.area, p.nombre as detalle
  from public.horario_personal p join per on per.area_id = p.area_id
  left join public.horario_salarios s on s.personal_id = p.id
  where p.activo and (s.salario is null or s.salario = 0)
  union all
  -- Sin cédula: la colilla sale con "—"
  select 2, 'Persona sin cédula', per.punto, per.area, p.nombre
  from public.horario_personal p join per on per.area_id = p.area_id
  where p.activo and coalesce(trim(p.documento), '') = ''
  union all
  -- Salario por debajo del mínimo (posible error al digitar)
  select 3, 'Salario menor al mínimo', per.punto, per.area, p.nombre || ': $' || s.salario
  from public.horario_personal p join per on per.area_id = p.area_id join public.horario_salarios s on s.personal_id = p.id
  where p.activo and s.salario > 0 and s.salario < (select smmlv from public.nomina_valores_anio where vigente_desde <= current_date order by vigente_desde desc limit 1)
  union all
  -- Salario fijo (sin extras ni recargos): confirmar que solo sean dirección y confianza
  select 4, 'Revisar: tiene salario fijo', per.punto, per.area, p.nombre || coalesce(' · ' || p.cargo, '')
  from public.horario_personal p join per on per.area_id = p.area_id
  where p.activo and p.salario_fijo
  union all
  -- Puntos sin NIT o razón social: la colilla sale sin NIT
  select 5, 'Punto sin NIT o razón social', l.name, '', coalesce(nullif(l.nit, ''), 'falta NIT') || ' · ' || coalesce(nullif(l.razon_social, ''), 'falta razón social')
  from public.locations l
  where exists (select 1 from public.areas a join con_personal c on c.area_id = a.id where a.location_id = l.id)
    and (coalesce(trim(l.nit), '') = '' or coalesce(trim(l.razon_social), '') = '')
  union all
  -- Áreas con personal y sin configuración de horarios / nómina
  select 6, 'Área sin parámetros de nómina', per.punto, per.area, ''
  from per join con_personal c on c.area_id = per.area_id
  where not exists (select 1 from public.horario_config hc where hc.area_id = per.area_id)
  union all
  -- Parámetros distintos a los acordados
  select 7, 'Parámetros distintos a los acordados', per.punto, per.area,
         hc.horas_mes || ' h · ' || hc.recargo_nocturno || '/' || hc.recargo_festivo || '/' || hc.recargo_dominical || '/' || hc.extra_diurna || '/' || hc.extra_nocturna
  from public.horario_config hc join per on per.area_id = hc.area_id
  where (hc.horas_mes, hc.recargo_nocturno, hc.recargo_festivo, hc.recargo_dominical, hc.extra_diurna, hc.extra_nocturna) is distinct from (210, 35, 90, 0, 25, 75)
  union all
  -- Semanas de la quincena actual sin horario programado (sin horario no se calculan horas)
  select 8, 'Semana sin horario programado', per.punto, per.area, 'semana del ' || to_char(l.lunes, 'DD/MM')
  from per join con_personal c on c.area_id = per.area_id
  cross join (select generate_series(date_trunc('week', case when extract(day from current_date) <= 15 then date_trunc('month', current_date)
                                                         else date_trunc('month', current_date) + interval '15 days' end), current_date, interval '7 days')::date as lunes) l
  where not exists (select 1 from public.horario_semanas s where s.area_id = per.area_id and s.lunes = l.lunes)
  union all
  -- Festivos: deben estar cargados al menos hasta fin del año siguiente
  select 9, 'Faltan festivos', '', '', 'cargados hasta ' || coalesce(to_char(max(fecha), 'DD/MM/YYYY'), 'ninguno')
  from public.horario_festivos having coalesce(max(fecha), '2000-01-01') < make_date(extract(year from current_date)::int, 12, 25)
  union all
  -- Salario mínimo y auxilio del año
  select 10, 'Falta el mínimo y auxilio de este año', '', '', 'último cargado: ' || coalesce(to_char(max(vigente_desde), 'DD/MM/YYYY'), 'ninguno')
  from public.nomina_valores_anio having coalesce(max(vigente_desde), '2000-01-01') < date_trunc('year', current_date)::date
  union all
  -- En diciembre: el mínimo y auxilio del año que viene (cargarlos ANTES de cerrar la quincena del 1 al 15 de enero)
  select 11, 'Falta el mínimo y auxilio del año que viene', '', '', 'cárgalos en Pre-nómina → Salario mínimo y auxilio por año'
  where extract(month from current_date) = 12
    and not exists (select 1 from public.nomina_valores_anio where vigente_desde = make_date(extract(year from current_date)::int + 1, 1, 1))
  union all
  -- Misma persona activa en dos áreas: le salen dos colillas, dos auxilios y la salud y pensión partidas
  select 12, 'Persona en dos áreas', min(per.punto), string_agg(per.area, ' y '), max(p.nombre) || coalesce(' · C.C. ' || nullif(trim(max(p.documento)), ''), '')
  from public.horario_personal p join per on per.area_id = p.area_id
  where p.activo
  group by coalesce(nullif(trim(p.documento), ''), lower(trim(p.nombre)))
  having count(*) > 1
  union all
  -- Sin fecha de ingreso: no se calculan bien liquidaciones, vacaciones pendientes ni el 50 % de propinas
  select 13, 'Persona sin fecha de ingreso', per.punto, per.area, p.nombre
  from public.horario_personal p join per on per.area_id = p.area_id
  where p.activo and p.fecha_ingreso is null
  union all
  -- Retirada pero todavía activa en Horarios
  select 14, 'Tiene fecha de retiro y sigue activa', per.punto, per.area, p.nombre || ' · retiro ' || to_char(p.fecha_retiro, 'DD/MM/YYYY')
  from public.horario_personal p join per on per.area_id = p.area_id
  where p.activo and p.fecha_retiro is not null and p.fecha_retiro < current_date
  union all
  -- Marcaciones dudosas sin revisar (últimos 45 días): cuentan para el pago hasta que el líder las revise
  select 15, 'Marcación dudosa sin revisar', per.punto, per.area, p.nombre || ' · ' || m.tipo || ' ' || to_char(m.at at time zone 'America/Bogota', 'DD/MM HH24:MI')
  from public.horario_marcaciones m join public.horario_personal p on p.id = m.personal_id join per on per.area_id = m.area_id
  where m.estado = 'valida' and m.dudosa and m.at > now() - interval '45 days'
  union all
  -- Entrada sin salida en días anteriores (últimos 45 días): al cerrar el turno se paga el turno completo programado
  select 16, 'Entrada sin salida', per.punto, per.area, p.nombre || ' · ' || to_char(u.fecha_turno, 'DD/MM')
  from (select distinct on (personal_id, fecha_turno) personal_id, area_id, fecha_turno, tipo
        from public.horario_marcaciones where estado = 'valida' and at > now() - interval '45 days'
        order by personal_id, fecha_turno, at desc) u
  join public.horario_personal p on p.id = u.personal_id join per on per.area_id = u.area_id
  where u.tipo = 'entrada' and u.fecha_turno < (now() at time zone 'America/Bogota')::date
  union all
  -- Persona activa sin rostro registrado: no puede marcar por cara
  select 17, 'Persona sin rostro registrado', per.punto, per.area, p.nombre
  from public.horario_personal p join per on per.area_id = p.area_id
  where p.activo and not exists (select 1 from public.horario_rostros r where r.personal_id = p.id)
  union all
  -- Punto con personal y sin ubicación: la marcación no revisa que estén en el restaurante
  select 18, 'Punto sin ubicación para marcar', l.name, '', 'Admin → Equipo → Puntos'
  from public.locations l
  where exists (select 1 from public.areas a join con_personal c on c.area_id = a.id where a.location_id = l.id)
    and (l.geo_lat is null or l.geo_lng is null)
) x
order by orden, punto, area, detalle;
