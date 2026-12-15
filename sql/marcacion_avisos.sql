-- Marcación: avisos por olvido y cierre automático (15-dic).
--   1) Si alguien no marca entrada a los 15 min (configurable) de su turno → aviso al líder del área por chat + notificación.
--   2) Si no marca salida 1 hora (configurable) después de terminar su turno → aviso al líder.
--   3) Si 6 horas después del turno la salida sigue abierta → se cierra sola a la hora programada del turno,
--      marcada como "automática"; el líder la confirma o corrige en En turno.
--   4) El director recibe a las 7 a. m. el resumen del día anterior de su sede.
--   Los avisos llegan desde "Avisos de marcación" (conversación de solo lectura en el chat).
-- No borra nada. Se puede correr más de una vez.

-- 1) Configuración por área
alter table public.horario_config add column if not exists avisos_activos boolean not null default true;
alter table public.horario_config add column if not exists aviso_llegada_min int not null default 15;
alter table public.horario_config add column if not exists aviso_salida_min int not null default 60;

-- 2) Marcaciones puestas por el servidor (cierre automático o corrección del líder con hora)
alter table public.horario_marcaciones add column if not exists automatica boolean not null default false;

-- 3) Avisos ya mandados (uno por persona, día y tipo)
create table if not exists public.horario_avisos (
  personal_id uuid not null references public.horario_personal(id) on delete cascade,
  fecha date not null,
  tipo text not null check (tipo in ('llegada', 'salida', 'cierre')),
  area_id uuid not null references public.areas(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (personal_id, fecha, tipo)
);
alter table public.horario_avisos enable row level security;
drop policy if exists horario_avisos_ver on public.horario_avisos;
create policy horario_avisos_ver on public.horario_avisos for select to authenticated using (public.horario_puede_editar(area_id));

-- 4) La hora y el día los pone la base; solo las funciones de abajo pueden fijarlos (marca 'horario.servidor').
create or replace function public.horario_marcacion_antes()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_ult record;
begin
  if coalesce(current_setting('horario.servidor', true), '') = '1' and new.at is not null and new.fecha_turno is not null then
    if new.marcado_por is null then new.marcado_por := public.nombre_usuario_actual(); end if;
    return new;
  end if;
  new.automatica := false;
  new.at := now();
  new.marcado_por := public.nombre_usuario_actual();
  if new.tipo = 'entrada' then
    new.fecha_turno := (new.at at time zone 'America/Bogota')::date;
  else
    -- La salida pertenece a la última entrada abierta de las últimas 18 horas.
    select m.* into v_ult from public.horario_marcaciones m
    where m.personal_id = new.personal_id and m.estado = 'valida' and m.at > new.at - interval '18 hours'
    order by m.at desc limit 1;
    new.fecha_turno := case when v_ult.tipo = 'entrada' then v_ult.fecha_turno else (new.at at time zone 'America/Bogota')::date end;
  end if;
  return new;
end;
$$;

-- La ubicación no aplica a las que pone el servidor.
create or replace function public.horario_marcacion_geo()
returns trigger language plpgsql security definer set search_path = public as $$
declare v record;
begin
  new.geo_metros := null; new.geo_estado := null;
  if not coalesce(new.manual, false) and not (coalesce(current_setting('horario.servidor', true), '') = '1') then
    select * into v from public.horario_geo_evaluar(new.area_id, new.geo_lat, new.geo_lng, new.geo_precision_m);
    if v.estado = 'fuera' then raise exception 'Estás fuera del rango del restaurante (a % m). No se guardó la marcación.', v.metros; end if;
    if v.estado = 'sin_ubicacion' then raise exception 'No hay ubicación del equipo. No se guardó la marcación.'; end if;
    new.geo_metros := v.metros; new.geo_estado := v.estado;
  end if;
  new.geo_lat := null; new.geo_lng := null; new.geo_precision_m := null;
  return new;
end;
$$;

-- 5) Inicio y fin programados del turno de una persona en un día (fin al día siguiente si pasa la medianoche)
create or replace function public.horario_turno_rango(p_personal uuid, p_fecha date, out inicio timestamptz, out fin timestamptz)
language plpgsql stable security definer set search_path = public as $$
declare v_tr jsonb; v_t jsonb; v_a int; v_b int; v_min int; v_max int;
begin
  select case when jsonb_array_length(coalesce(asg.tramos, '[]'::jsonb)) > 0 then asg.tramos else coalesce(tu.tramos, '[]'::jsonb) end into v_tr
  from public.horario_asignaciones asg join public.horario_semanas se on se.id = asg.semana_id
  left join public.horario_turnos tu on tu.id = asg.turno_id
  where asg.personal_id = p_personal and se.lunes + (asg.dia - 1) = p_fecha and asg.tipo <> 'descanso'
  limit 1;
  if v_tr is null or jsonb_array_length(v_tr) = 0 then return; end if;
  for v_t in select * from jsonb_array_elements(v_tr) loop
    begin
      v_a := extract(epoch from (v_t->>'desde')::time) / 60; v_b := extract(epoch from (v_t->>'hasta')::time) / 60;
    exception when others then continue; end;
    if v_b <= v_a then v_b := v_b + 1440; end if;
    v_min := least(coalesce(v_min, v_a), v_a); v_max := greatest(coalesce(v_max, v_b), v_b);
  end loop;
  if v_min is null then return; end if;
  inicio := (p_fecha::timestamp + make_interval(mins => v_min)) at time zone 'America/Bogota';
  fin := (p_fecha::timestamp + make_interval(mins => v_max)) at time zone 'America/Bogota';
end;
$$;
revoke execute on function public.horario_turno_rango(uuid, date) from public, anon;
grant execute on function public.horario_turno_rango(uuid, date) to authenticated, service_role;

-- 6) Guardar una marcación con hora fijada por el servidor (uso interno)
create or replace function public.horario_marcacion_servidor(p_personal uuid, p_tipo text, p_at timestamptz, p_fecha date,
  p_automatica boolean, p_dudosa boolean, p_manual boolean, p_marcado_por text)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_area uuid; v_id uuid;
begin
  select area_id into v_area from public.horario_personal where id = p_personal;
  perform set_config('horario.servidor', '1', true);
  insert into public.horario_marcaciones (area_id, personal_id, tipo, at, fecha_turno, automatica, dudosa, manual, marcado_por, estado)
  values (v_area, p_personal, p_tipo, p_at, p_fecha, p_automatica, p_dudosa, p_manual, p_marcado_por, 'valida')
  returning id into v_id;
  perform set_config('horario.servidor', '', true);
  return v_id;
end;
$$;
revoke execute on function public.horario_marcacion_servidor(uuid, text, timestamptz, date, boolean, boolean, boolean, text) from public, anon, authenticated;

-- Cierra la entrada abierta de un día: a la hora programada del fin del turno (sin turno: entrada + 8 h, dudosa).
create or replace function public.horario_cerrar_salida_auto(p_personal uuid, p_fecha date, p_dudosa boolean, p_por text)
returns timestamptz language plpgsql security definer set search_path = public as $$
declare v_ult record; v_fin timestamptz; v_dudosa boolean := p_dudosa;
begin
  select m.tipo, m.at into v_ult from public.horario_marcaciones m
  where m.personal_id = p_personal and m.fecha_turno = p_fecha and m.estado = 'valida' order by m.at desc limit 1;
  if not found or v_ult.tipo <> 'entrada' then return null; end if;
  select r.fin into v_fin from public.horario_turno_rango(p_personal, p_fecha) r;
  if v_fin is null or v_fin <= v_ult.at then v_fin := v_ult.at + interval '8 hours'; v_dudosa := true; end if;
  if v_fin > now() then v_fin := now(); end if;
  perform public.horario_marcacion_servidor(p_personal, 'salida', v_fin, p_fecha, true, v_dudosa, false, p_por);
  return v_fin;
end;
$$;
revoke execute on function public.horario_cerrar_salida_auto(uuid, date, boolean, text) from public, anon, authenticated;

-- 7) Pantalla de marcación: alguien marca entrada con la salida de un día anterior abierta.
--    p_confirma: la persona dice que salió a la hora de su turno (si no, queda dudosa para el líder).
create or replace function public.horario_cerrar_olvido(p_personal uuid, p_confirma boolean)
returns timestamptz language plpgsql security definer set search_path = public as $$
declare v_area uuid; v_fecha date;
begin
  select area_id into v_area from public.horario_personal where id = p_personal;
  if v_area is null or not (public.horario_puede_editar(v_area) or public.has_area_access(v_area)) then raise exception 'Sin permiso'; end if;
  select m.fecha_turno into v_fecha from public.horario_marcaciones m
  where m.personal_id = p_personal and m.estado = 'valida' order by m.at desc limit 1;
  if v_fecha is null or v_fecha >= (now() at time zone 'America/Bogota')::date then return null; end if;
  return public.horario_cerrar_salida_auto(p_personal, v_fecha, not p_confirma,
    case when p_confirma then 'La persona (salió a la hora del turno)' else 'La persona (no recuerda la hora)' end);
end;
$$;
revoke execute on function public.horario_cerrar_olvido(uuid, boolean) from public, anon;
grant execute on function public.horario_cerrar_olvido(uuid, boolean) to authenticated, service_role;

-- 8) En turno: el líder marca una entrada o salida olvidada con la hora real (HH:MM, hoy o la noche del turno).
create or replace function public.horario_marcar_lider(p_personal uuid, p_tipo text, p_hora text)
returns timestamptz language plpgsql security definer set search_path = public as $$
declare v_area uuid; v_hoy date := (now() at time zone 'America/Bogota')::date; v_ult record; v_at timestamptz; v_fecha date;
begin
  select area_id into v_area from public.horario_personal where id = p_personal;
  if v_area is null or not public.horario_puede_editar(v_area) then raise exception 'Solo un admin o un líder puede marcar por otra persona'; end if;
  if p_tipo not in ('entrada', 'salida') then raise exception 'Tipo no válido'; end if;
  select m.tipo, m.at, m.fecha_turno into v_ult from public.horario_marcaciones m
  where m.personal_id = p_personal and m.estado = 'valida' and m.at > now() - interval '30 hours' order by m.at desc limit 1;
  if p_tipo = 'entrada' then
    if v_ult.tipo = 'entrada' then raise exception 'Ya tiene una entrada abierta: márcale la salida'; end if;
    v_fecha := v_hoy;
    v_at := (v_hoy + p_hora::time) at time zone 'America/Bogota';
    if v_at > now() then v_at := v_at - interval '1 day'; v_fecha := v_hoy - 1; end if;
  else
    if v_ult.tipo is distinct from 'entrada' then raise exception 'No tiene una entrada abierta'; end if;
    v_fecha := v_ult.fecha_turno;
    v_at := (v_fecha + p_hora::time) at time zone 'America/Bogota';
    while v_at <= v_ult.at loop v_at := v_at + interval '1 day'; end loop;
    if v_at > now() then raise exception 'Esa hora todavía no ha pasado'; end if;
  end if;
  perform public.horario_marcacion_servidor(p_personal, p_tipo, v_at, v_fecha, false, false, true,
    public.nombre_usuario_actual() || ' (en En turno)');
  return v_at;
end;
$$;
revoke execute on function public.horario_marcar_lider(uuid, text, text) from public, anon;
grant execute on function public.horario_marcar_lider(uuid, text, text) to authenticated, service_role;

-- 9) Revisar una salida automática: confirmarla (p_hora null) o corregir la hora (HH:MM).
create or replace function public.horario_revisar_salida_auto(p_id uuid, p_hora text)
returns void language plpgsql security definer set search_path = public as $$
declare v record; v_ent timestamptz; v_at timestamptz;
begin
  select * into v from public.horario_marcaciones where id = p_id and automatica;
  if not found then raise exception 'No encontré la salida automática'; end if;
  if not public.horario_puede_editar(v.area_id) then raise exception 'Solo un admin o un líder puede revisar marcaciones'; end if;
  v_at := v.at;
  if p_hora is not null and p_hora <> '' then
    select max(m.at) into v_ent from public.horario_marcaciones m
    where m.personal_id = v.personal_id and m.fecha_turno = v.fecha_turno and m.estado = 'valida' and m.tipo = 'entrada' and m.at < v.at;
    v_at := (v.fecha_turno + p_hora::time) at time zone 'America/Bogota';
    while v_ent is not null and v_at <= v_ent loop v_at := v_at + interval '1 day'; end loop;
    if v_at > now() then raise exception 'Esa hora todavía no ha pasado'; end if;
  end if;
  update public.horario_marcaciones set at = v_at, dudosa = false, revisada_por = public.nombre_usuario_actual(), revisada_at = now()
  where id = p_id;
end;
$$;
revoke execute on function public.horario_revisar_salida_auto(uuid, text) from public, anon;
grant execute on function public.horario_revisar_salida_auto(uuid, text) to authenticated, service_role;

-- 10) Chat: conversación "Avisos de marcación" (una por persona, de solo lectura; los mensajes no tienen autor)
alter table public.chat_mensajes alter column autor_id drop not null;
alter table public.chat_conversaciones drop constraint if exists chat_conversaciones_tipo_check;
alter table public.chat_conversaciones add constraint chat_conversaciones_tipo_check check (tipo in ('punto', 'directo', 'avisos'));
alter table public.chat_conversaciones drop constraint if exists chat_conv_forma;
alter table public.chat_conversaciones add constraint chat_conv_forma check (
  (tipo = 'punto' and location_id is not null and usuario_a is null and usuario_b is null) or
  (tipo = 'directo' and location_id is null and usuario_a is not null and usuario_b is not null and usuario_a < usuario_b) or
  (tipo = 'avisos' and location_id is null and usuario_a is not null and usuario_b is null));
create unique index if not exists chat_conv_avisos_uq on public.chat_conversaciones(usuario_a) where tipo = 'avisos';

create or replace function public.chat_puede_ver(p_conv uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.chat_conversaciones c
    where c.id = p_conv
      and ((c.tipo = 'punto' and public.has_location_access(c.location_id))
        or (c.tipo = 'directo' and auth.uid() in (c.usuario_a, c.usuario_b))
        or (c.tipo = 'avisos' and auth.uid() = c.usuario_a)));
$$;

drop policy if exists "chat msg: escribir" on public.chat_mensajes;
create policy "chat msg: escribir" on public.chat_mensajes
  for insert to authenticated with check (autor_id = auth.uid() and public.chat_puede_ver(conversacion_id)
    and not exists (select 1 from public.chat_conversaciones c where c.id = conversacion_id and c.tipo = 'avisos'));

create or replace function public.chat_tras_mensaje()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  update public.chat_conversaciones
  set ultimo_at = new.created_at,
      ultimo_texto = case when coalesce(trim(new.texto), '') = '' then '📷 Foto' else left(new.texto, 140) end,
      ultimo_autor = new.autor_nombre
  where id = new.conversacion_id;
  if new.autor_id is not null then
    insert into public.chat_lecturas (conversacion_id, user_id, leido_at)
    values (new.conversacion_id, new.autor_id, new.created_at)
    on conflict (conversacion_id, user_id) do update set leido_at = excluded.leido_at;
  end if;
  return new;
end;
$$;

create or replace function public.chat_mis_conversaciones(p_location_id uuid)
returns table (id uuid, tipo text, titulo text, subtitulo text, otro_id uuid, ultimo_at timestamptz,
               ultimo_texto text, ultimo_autor text, no_leidos integer)
language sql stable security definer set search_path = public as $$
  select c.id, c.tipo,
    case when c.tipo = 'punto' then l.name when c.tipo = 'avisos' then 'Avisos de marcación' else coalesce(nullif(trim(po.name), ''), 'Sin nombre') end,
    case when c.tipo = 'punto' then 'Todo el punto' when c.tipo = 'avisos' then 'Mensajes automáticos' else
      coalesce((select string_agg(distinct a.name, ', ') from public.user_areas ua join public.areas a on a.id = ua.area_id
        where ua.user_id = po.id and a.location_id = p_location_id), 'Otro punto') end,
    po.id, c.ultimo_at, c.ultimo_texto, c.ultimo_autor,
    (select count(*)::int from public.chat_mensajes m
      where m.conversacion_id = c.id and m.autor_id is distinct from auth.uid()
        and m.created_at > coalesce((select r.leido_at from public.chat_lecturas r where r.conversacion_id = c.id and r.user_id = auth.uid()), '-infinity'::timestamptz))
  from public.chat_conversaciones c
  left join public.locations l on l.id = c.location_id
  left join public.profiles po on c.tipo = 'directo' and po.id = case when c.usuario_a = auth.uid() then c.usuario_b else c.usuario_a end
  where (c.tipo = 'punto' and c.location_id = p_location_id and public.has_location_access(p_location_id))
     or (c.tipo = 'directo' and auth.uid() in (c.usuario_a, c.usuario_b))
     or (c.tipo = 'avisos' and c.usuario_a = auth.uid())
  order by (c.tipo = 'punto') desc, c.ultimo_at desc;
$$;

-- Manda un aviso a una persona (la notificación al celular la manda el disparador del chat)
create or replace function public.horario_aviso_chat(p_user uuid, p_lugar text, p_texto text)
returns void language plpgsql security definer set search_path = public as $$
declare v_conv uuid;
begin
  insert into public.chat_conversaciones (tipo, usuario_a) values ('avisos', p_user)
  on conflict (usuario_a) where tipo = 'avisos' do nothing;
  select id into v_conv from public.chat_conversaciones where tipo = 'avisos' and usuario_a = p_user;
  insert into public.chat_mensajes (conversacion_id, autor_id, autor_nombre, autor_area, texto)
  values (v_conv, null, 'Avisos de marcación', p_lugar, left(p_texto, 4000));
end;
$$;
revoke execute on function public.horario_aviso_chat(uuid, text, text) from public, anon, authenticated;

-- A quién le llegan los avisos de un área: sus líderes de horario; si no tiene, los admin con acceso al área.
create or replace function public.horario_aviso_destinos(p_area uuid)
returns setof uuid language sql stable security definer set search_path = public as $$
  select ua.user_id from public.user_areas ua where ua.area_id = p_area and ua.lider_horarios
  union
  select ua.user_id from public.user_areas ua join public.profiles p on p.id = ua.user_id
  where ua.area_id = p_area and (p.role = 'admin' or p.is_super_admin)
    and not exists (select 1 from public.user_areas x where x.area_id = p_area and x.lider_horarios);
$$;
revoke execute on function public.horario_aviso_destinos(uuid) from public, anon, authenticated;

-- 11) Revisión cada 5 minutos
create or replace function public.horario_avisos_revisar()
returns int language plpgsql security definer set search_path = public as $$
declare
  r record; v_now timestamptz := now(); v_hoy date := (now() at time zone 'America/Bogota')::date;
  v_lineas jsonb := '{}'::jsonb; v_linea text; v_area text; v_u uuid; v_lugar text; v_n int := 0; v_cerro timestamptz;
  hora constant text := 'FMHH12:MI am';
begin
  for r in
    select p.id as pid, p.nombre, p.area_id, f.fecha, rg.inicio, rg.fin,
           coalesce(c.aviso_llegada_min, 15) as lleg, coalesce(c.aviso_salida_min, 60) as sal,
           (select m.tipo from public.horario_marcaciones m where m.personal_id = p.id and m.fecha_turno = f.fecha and m.estado = 'valida' order by m.at desc limit 1) as ult
    from public.horario_config c
    join public.horario_personal p on p.area_id = c.area_id and p.activo
    cross join (values (v_hoy - 1), (v_hoy)) as f(fecha)
    cross join lateral public.horario_turno_rango(p.id, f.fecha) rg
    where coalesce(c.avisos_activos, true) and rg.inicio is not null
      and not exists (select 1 from public.horario_novedades n where n.personal_id = p.id and f.fecha between n.desde and n.hasta and n.tipo <> 'retardo')
  loop
    v_linea := null;
    if r.ult is null and v_now >= r.inicio + make_interval(mins => r.lleg) and v_now < r.fin then
      insert into public.horario_avisos (personal_id, fecha, tipo, area_id) values (r.pid, r.fecha, 'llegada', r.area_id) on conflict do nothing;
      if found then v_linea := '• ' || r.nombre || ' no ha marcado entrada (turno ' || lower(to_char(r.inicio at time zone 'America/Bogota', hora)) || ').'; end if;
    elsif r.ult = 'entrada' and v_now >= r.fin + interval '6 hours' then
      v_cerro := public.horario_cerrar_salida_auto(r.pid, r.fecha, false, 'Cierre automático');
      insert into public.horario_avisos (personal_id, fecha, tipo, area_id) values (r.pid, r.fecha, 'cierre', r.area_id) on conflict do nothing;
      if v_cerro is not null then v_linea := '• ' || r.nombre || ': salida cerrada sola a las ' || lower(to_char(v_cerro at time zone 'America/Bogota', hora)) || ' (hora del turno). Confírmala o corrígela en Horarios → En turno.'; end if;
    elsif r.ult = 'entrada' and v_now >= r.fin + make_interval(mins => r.sal) then
      insert into public.horario_avisos (personal_id, fecha, tipo, area_id) values (r.pid, r.fecha, 'salida', r.area_id) on conflict do nothing;
      if found then v_linea := '• ' || r.nombre || ' no ha marcado salida (su turno terminó a las ' || lower(to_char(r.fin at time zone 'America/Bogota', hora)) || ').'; end if;
    end if;
    if v_linea is not null then
      v_lineas := jsonb_set(v_lineas, array[r.area_id::text], coalesce(v_lineas->(r.area_id::text), '[]'::jsonb) || to_jsonb(v_linea));
    end if;
  end loop;

  -- Entradas abiertas sin turno en el horario: se cierran 16 h después, a las 8 h de trabajo, dudosas.
  for r in
    select distinct on (m.personal_id) m.personal_id as pid, m.fecha_turno as fecha, m.area_id, m.tipo, m.at, p.nombre
    from public.horario_marcaciones m join public.horario_personal p on p.id = m.personal_id
    where m.estado = 'valida' and m.at > v_now - interval '3 days'
    order by m.personal_id, m.at desc
  loop
    if r.tipo = 'entrada' and r.at < v_now - interval '16 hours'
       and (select x.fin from public.horario_turno_rango(r.pid, r.fecha) x) is null then
      v_cerro := public.horario_cerrar_salida_auto(r.pid, r.fecha, true, 'Cierre automático');
      insert into public.horario_avisos (personal_id, fecha, tipo, area_id) values (r.pid, r.fecha, 'cierre', r.area_id) on conflict do nothing;
      if v_cerro is not null then
        v_lineas := jsonb_set(v_lineas, array[r.area_id::text], coalesce(v_lineas->(r.area_id::text), '[]'::jsonb)
          || to_jsonb('• ' || r.nombre || ': no tenía turno y no marcó salida; se cerró a las 8 horas (' || lower(to_char(v_cerro at time zone 'America/Bogota', hora)) || '). Revísala en Horarios → En turno.'));
      end if;
    end if;
  end loop;

  for v_area in select jsonb_object_keys(v_lineas) loop
    select l.name || ' · ' || a.name into v_lugar from public.areas a join public.locations l on l.id = a.location_id where a.id = v_area::uuid;
    for v_u in select public.horario_aviso_destinos(v_area::uuid) loop
      perform public.horario_aviso_chat(v_u, v_lugar, coalesce(v_lugar, '') || E'\n' ||
        (select string_agg(x, E'\n') from jsonb_array_elements_text(v_lineas->v_area) x));
      v_n := v_n + 1;
    end loop;
  end loop;
  return v_n;
end;
$$;
revoke execute on function public.horario_avisos_revisar() from public, anon, authenticated;

-- 12) Resumen de la mañana para el director de cada sede (lo del día anterior)
create or replace function public.horario_avisos_resumen()
returns int language plpgsql security definer set search_path = public as $$
declare v_ayer date := (now() at time zone 'America/Bogota')::date - 1; l record; v_txt text; v_u uuid; v_n int := 0;
begin
  for l in
    select lo.id, lo.name,
      count(*) filter (where av.tipo = 'llegada' and not exists (select 1 from public.horario_marcaciones m where m.personal_id = av.personal_id and m.fecha_turno = av.fecha and m.estado = 'valida')) as faltaron,
      count(*) filter (where av.tipo = 'llegada') as tarde,
      count(*) filter (where av.tipo = 'salida') as sin_salida,
      count(*) filter (where av.tipo = 'cierre') as cierres
    from public.horario_avisos av join public.areas a on a.id = av.area_id join public.locations lo on lo.id = a.location_id
    where av.fecha = v_ayer group by lo.id, lo.name
  loop
    v_txt := 'Resumen de marcación de ayer · ' || l.name || E'\n'
      || '• ' || l.tarde || ' aviso(s) de entrada sin marcar' || case when l.faltaron > 0 then ' (' || l.faltaron || ' nunca marcó)' else '' end || E'\n'
      || '• ' || l.sin_salida || ' salida(s) sin marcar a tiempo' || E'\n'
      || '• ' || l.cierres || ' salida(s) cerradas automáticamente' || E'\n'
      || 'Personas: ' || (select coalesce(string_agg(DISTINCT p.nombre, ', '), '') from public.horario_avisos av join public.horario_personal p on p.id = av.personal_id
          join public.areas a on a.id = av.area_id where av.fecha = v_ayer and a.location_id = l.id);
    for v_u in select distinct p.id from public.profiles p join public.user_locations ul on ul.user_id = p.id
               where ul.location_id = l.id and p.cargo = 'director' loop
      perform public.horario_aviso_chat(v_u, l.name, v_txt);
      v_n := v_n + 1;
    end loop;
  end loop;
  return v_n;
end;
$$;
revoke execute on function public.horario_avisos_resumen() from public, anon, authenticated;

-- 13) Programación (hora del servidor en UTC: 12:00 UTC = 7:00 a. m. en Colombia)
do $$ begin perform cron.unschedule('horario-avisos'); exception when others then null; end $$;
do $$ begin perform cron.unschedule('horario-avisos-resumen'); exception when others then null; end $$;
select cron.schedule('horario-avisos', '*/5 * * * *', 'select public.horario_avisos_revisar()');
select cron.schedule('horario-avisos-resumen', '0 12 * * *', 'select public.horario_avisos_resumen()');

notify pgrst, 'reload schema';

-- Debe mostrar las 2 tareas programadas
select jobname, schedule from cron.job where jobname like 'horario-avisos%' order by 1;
