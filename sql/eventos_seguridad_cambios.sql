-- Eventos: seguridad y seguimiento de cambios después de confirmado (decisiones de Miguel, 11 dic 2026).
-- 1) Responsable obligatorio = la persona con la sesión iniciada al crear el evento (no se puede poner otro ni cambiarlo).
-- 2) Historial (eventos_cambios): cada cambio a un evento CONFIRMADO queda guardado (quién, cuándo, campo, antes → después,
--    motivo). Lo escribe la base con un trigger: no se puede saltar desde la app y nadie lo edita ni lo borra.
-- 3) Cambiar un evento confirmado exige motivo (columna cambio_motivo, que la base vacía después de usarla).
-- 4) Un evento confirmado no se borra (solo se cancela); borrarlo queda solo para el super admin.
-- 5) Al modificar un evento confirmado le llega un mensaje al chat del restaurante con el resumen del cambio.
-- No borra datos. Se puede correr más de una vez.

alter table public.costeo_eventos
  add column if not exists cambio_motivo text,
  add column if not exists cambios_confirmado integer not null default 0;

-- Historial
create table if not exists public.eventos_cambios (
  id bigint generated always as identity primary key,
  evento_id uuid not null references public.costeo_eventos(id) on delete cascade,
  tabla text not null default 'costeo_eventos',
  campo text not null,
  etiqueta text,
  antes jsonb,
  despues jsonb,
  motivo text,
  usuario_id uuid default auth.uid(),
  usuario_nombre text,
  created_at timestamptz not null default now()
);
create index if not exists eventos_cambios_evento_idx on public.eventos_cambios(evento_id, created_at desc);
alter table public.eventos_cambios enable row level security;

-- Solo lectura: lo ve quien ve el evento (los cambios del seguimiento comercial, solo quien ve el seguimiento).
-- Sin políticas de insertar/editar/borrar: solo escribe el trigger.
drop policy if exists eventos_cambios_ver on public.eventos_cambios;
create policy eventos_cambios_ver on public.eventos_cambios for select to authenticated
  using (
    public.seguimiento_puede_editar()
    or (exists (select 1 from public.costeo_eventos e where e.id = eventos_cambios.evento_id)
        and (tabla = 'costeo_eventos' or public.is_eventos_user()))
  );
revoke insert, update, delete on public.eventos_cambios from anon, authenticated;

-- Nombre legible de cada campo
create or replace function public.evento_campo_etiqueta(p_campo text)
returns text language sql immutable as $$
  select case p_campo
    when 'nombre' then 'Nombre' when 'cliente' then 'Cliente' when 'fecha' then 'Fecha' when 'horario' then 'Horario'
    when 'invitados' then 'Invitados' when 'items' then 'Productos' when 'tiempos' then 'Menú por tiempos'
    when 'personal' then 'Personal' when 'otros' then 'Otros cobros' when 'margen_personal_pct' then 'Margen de personal %'
    when 'descuento_tipo' then 'Tipo de descuento' when 'descuento_valor' then 'Descuento' when 'servicio_pct' then 'Servicio %'
    when 'iva_extras_pct' then 'IVA extras %' when 'impoconsumo_pct' then 'Impoconsumo %' when 'anticipo_pct' then 'Anticipo %'
    when 'encargado' then 'Responsable' when 'comision_pct' then 'Comisión %' when 'restaurante_id' then 'Restaurante'
    when 'estado' then 'Estado' when 'notas' then 'Notas' when 'version_calculo' then 'Versión de cálculo'
    when 'location_id' then 'Punto de origen'
    when 'contacto' then 'Contacto' when 'tipo_evento' then 'Tipo de evento' when 'medio_llegada' then 'Medio de llegada'
    when 'referido_por' then 'Referido por' when 'exclusividad' then 'Exclusividad' when 'estado_detalle' then 'Detalle del estado'
    when 'tabla_abonos' then 'Tabla de abonos' when 'valor_manual' then 'Valor manual' when 'anticipo_valor' then 'Valor del anticipo'
    when 'anticipo_fecha' then 'Fecha del anticipo' when 'anticipo_nota' then 'Nota del anticipo'
    when 'contabilidad_aprobado' then 'Aprobado por contabilidad' when 'reporte_enviado' then 'Reporte enviado'
    when 'reporte_fecha' then 'Fecha del reporte' when 'bloqueo_reservas' then 'Bloqueo de reservas' when 'factura' then 'Factura'
    else p_campo end;
$$;

create or replace function public.evento_valor_texto(p_campo text, v jsonb)
returns text language plpgsql stable security definer set search_path = public as $$
begin
  if v is null or v = 'null'::jsonb then return 'vacío'; end if;
  if jsonb_typeof(v) in ('array', 'object') then return null; end if;   -- listas: solo "cambió"
  if p_campo = 'restaurante_id' then
    return coalesce((select name from public.locations where id = (v #>> '{}')::uuid), v #>> '{}');
  end if;
  if jsonb_typeof(v) = 'boolean' then return case when (v #>> '{}')::boolean then 'sí' else 'no' end; end if;
  return left(v #>> '{}', 120);
end;
$$;

create or replace function public.usuario_nombre_actual()
returns text language sql stable security definer set search_path = public as $$
  select coalesce(nullif(trim((select name from public.profiles where id = auth.uid())), ''),
                  (select email from auth.users where id = auth.uid()), 'Sistema');
$$;

-- 1) Responsable = sesión iniciada (al crear); nunca cambia después.
create or replace function public.eventos_responsable()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    if auth.uid() is not null then
      new.created_by := auth.uid();
      new.encargado := public.usuario_nombre_actual();
    end if;
    if coalesce(trim(new.encargado), '') = '' then raise exception 'El evento necesita un responsable'; end if;
  else
    new.created_by := old.created_by;
    if coalesce(trim(old.encargado), '') <> '' then new.encargado := old.encargado; end if;
  end if;
  return new;
end;
$$;
drop trigger if exists eventos_responsable on public.costeo_eventos;
drop trigger if exists eventos_a_responsable on public.costeo_eventos;
-- "a_" para que corra antes que eventos_registrar_cambios (los BEFORE van en orden alfabético).
create trigger eventos_a_responsable before insert or update on public.costeo_eventos
  for each row execute function public.eventos_responsable();

-- 2, 3 y 5) Cambios a un evento confirmado: motivo obligatorio, historial y aviso al chat del restaurante.
create or replace function public.eventos_registrar_cambios()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  o jsonb := to_jsonb(old); n jsonb := to_jsonb(new); k text;
  ignorar text[] := array['id','created_at','created_by','estado_por','estado_at','cambio_motivo','cambios_confirmado'];
  motivo text := nullif(trim(new.cambio_motivo), '');
  quien text := public.usuario_nombre_actual();
  lineas text[] := '{}'; a text; d text; conv uuid; loc uuid; texto text;
begin
  new.cambio_motivo := null;
  if old.estado is distinct from 'confirmado' then return new; end if;
  n := to_jsonb(new);
  for k in select jsonb_object_keys(n) loop
    if k = any(ignorar) or (o -> k) is not distinct from (n -> k) then continue; end if;
    if motivo is null and auth.uid() is not null then
      raise exception 'Este evento ya está confirmado: escribe el motivo del cambio';
    end if;
    insert into public.eventos_cambios (evento_id, tabla, campo, etiqueta, antes, despues, motivo, usuario_nombre)
    values (new.id, 'costeo_eventos', k, public.evento_campo_etiqueta(k), o -> k, n -> k, motivo, quien);
    a := public.evento_valor_texto(k, o -> k); d := public.evento_valor_texto(k, n -> k);
    lineas := lineas || ('• ' || public.evento_campo_etiqueta(k) || case when a is null or d is null then ': cambió' else ': ' || a || ' → ' || d end);
  end loop;
  if array_length(lineas, 1) is null then return new; end if;
  new.cambios_confirmado := coalesce(old.cambios_confirmado, 0) + 1;

  texto := '⚠️ Evento confirmado modificado: ' || new.nombre
        || coalesce(' (' || to_char(new.fecha, 'DD/MM/YYYY') || ')', '') || E'\n'
        || array_to_string(lineas, E'\n') || E'\nMotivo: ' || coalesce(motivo, '—') || E'\nPor: ' || quien;
  -- Chat del restaurante del evento (y del anterior si se cambió de restaurante).
  if auth.uid() is not null then
    for loc in select distinct x from unnest(array[new.restaurante_id, old.restaurante_id]) x where x is not null loop
      insert into public.chat_conversaciones (tipo, location_id) values ('punto', loc)
      on conflict (location_id) where tipo = 'punto' do nothing;
      select id into conv from public.chat_conversaciones where tipo = 'punto' and location_id = loc;
      if conv is not null then
        insert into public.chat_mensajes (conversacion_id, autor_id, autor_nombre, autor_area, texto)
        values (conv, auth.uid(), quien, 'Eventos', left(texto, 4000));
      end if;
    end loop;
  end if;
  return new;
end;
$$;
drop trigger if exists eventos_registrar_cambios on public.costeo_eventos;
create trigger eventos_registrar_cambios before update on public.costeo_eventos
  for each row execute function public.eventos_registrar_cambios();

-- Seguimiento comercial de un evento confirmado: queda en el historial (sin motivo obligatorio ni aviso al restaurante).
create or replace function public.eventos_seguimiento_registrar()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  o jsonb := to_jsonb(old); n jsonb := to_jsonb(new); k text;
  ignorar text[] := array['evento_id','actualizado_por','updated_at','contabilidad_por','contabilidad_at','created_at'];
  quien text := public.usuario_nombre_actual();
begin
  if not exists (select 1 from public.costeo_eventos e where e.id = new.evento_id and e.estado = 'confirmado') then return new; end if;
  for k in select jsonb_object_keys(n) loop
    if k = any(ignorar) or (o -> k) is not distinct from (n -> k) then continue; end if;
    insert into public.eventos_cambios (evento_id, tabla, campo, etiqueta, antes, despues, usuario_nombre)
    values (new.evento_id, 'eventos_seguimiento', k, public.evento_campo_etiqueta(k), o -> k, n -> k, quien);
  end loop;
  return new;
end;
$$;
drop trigger if exists eventos_seguimiento_registrar on public.eventos_seguimiento;
create trigger eventos_seguimiento_registrar after update on public.eventos_seguimiento
  for each row execute function public.eventos_seguimiento_registrar();

-- 4) Borrar: confirmados solo el super admin.
drop policy if exists costeo_eventos_delete on public.costeo_eventos;
create policy costeo_eventos_delete on public.costeo_eventos for delete to authenticated
  using (public.is_super_admin() or (public.seguimiento_puede_editar() and estado is distinct from 'confirmado'));

notify pgrst, 'reload schema';

-- Revisión: deben salir los 3 triggers y la política de borrar.
select tgname from pg_trigger where tgname in ('eventos_a_responsable', 'eventos_registrar_cambios', 'eventos_seguimiento_registrar');
select policyname, qual from pg_policies where tablename = 'costeo_eventos' and cmd = 'DELETE';
