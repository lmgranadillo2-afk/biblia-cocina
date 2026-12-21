-- Tope de horas por persona OBLIGATORIO (decisión de Miguel, 21 dic 2026): a quien tiene tope (ej. sabatinos de Canta
-- Corazón, 36 h) no se le pueden programar más horas en la semana, salvo que Recursos humanos (o super admin) lo autorice
-- para esa semana. Lo revisa la base de datos, no solo la app. Correr DESPUÉS de sql/horarios_tope_horas_persona.sql.
-- Se puede correr más de una vez; no borra datos. Las semanas ya guardadas no cambian: solo se bloquea lo que SUBA horas.

create table if not exists public.horario_tope_autorizaciones (
  id uuid primary key default gen_random_uuid(),
  personal_id uuid not null references public.horario_personal(id) on delete cascade,
  area_id uuid not null references public.areas(id) on delete cascade,
  lunes date not null check (extract(isodow from lunes) = 1),
  horas_max numeric(4,1) not null check (horas_max > 0 and horas_max <= 60),
  motivo text not null check (length(trim(motivo)) >= 5),
  autorizado_por text,
  autorizado_por_id uuid default auth.uid(),
  created_at timestamptz not null default now(),
  unique (personal_id, lunes)
);
alter table public.horario_tope_autorizaciones enable row level security;
drop policy if exists tope_aut_ver on public.horario_tope_autorizaciones;
create policy tope_aut_ver on public.horario_tope_autorizaciones for select to authenticated
  using (public.has_area_access(area_id) or public.es_rrhh() or public.is_super_admin());
drop policy if exists tope_aut_crear on public.horario_tope_autorizaciones;
create policy tope_aut_crear on public.horario_tope_autorizaciones for insert to authenticated
  with check (public.es_rrhh() or public.is_super_admin());
drop policy if exists tope_aut_editar on public.horario_tope_autorizaciones;
create policy tope_aut_editar on public.horario_tope_autorizaciones for update to authenticated
  using (public.es_rrhh() or public.is_super_admin()) with check (public.es_rrhh() or public.is_super_admin());
drop policy if exists tope_aut_quitar on public.horario_tope_autorizaciones;
create policy tope_aut_quitar on public.horario_tope_autorizaciones for delete to authenticated
  using (public.es_rrhh() or public.is_super_admin());

create or replace function public.horario_tope_aut_quien()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is not null then new.autorizado_por := public.nombre_usuario_actual(); new.autorizado_por_id := auth.uid(); end if;
  new.created_at := now();
  return new;
end;
$$;
revoke execute on function public.horario_tope_aut_quien() from public, anon, authenticated;
drop trigger if exists horario_tope_aut_quien on public.horario_tope_autorizaciones;
create trigger horario_tope_aut_quien before insert or update on public.horario_tope_autorizaciones
  for each row execute function public.horario_tope_aut_quien();

-- Al guardar una casilla: si la persona tiene tope y la semana le queda por encima (y la casilla subió horas), no se guarda.
-- AFTER para ver todas las filas del mismo guardado (copiar o proponer semana insertan varias juntas).
create or replace function public.horario_asig_tope()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_tope numeric; v_nombre text; v_lunes date; v_aut numeric; v_lim numeric; v_total numeric;
begin
  if new.tipo = 'descanso' then return null; end if;
  if TG_OP = 'UPDATE' and old.tipo <> 'descanso' and coalesce(new.horas, 0) <= coalesce(old.horas, 0) then return null; end if;
  select horas_max_semana, nombre into v_tope, v_nombre from public.horario_personal where id = new.personal_id;
  if v_tope is null then return null; end if;
  select lunes into v_lunes from public.horario_semanas where id = new.semana_id;
  select horas_max into v_aut from public.horario_tope_autorizaciones where personal_id = new.personal_id and lunes = v_lunes;
  v_lim := greatest(v_tope, coalesce(v_aut, 0));
  select coalesce(sum(horas), 0) into v_total from public.horario_asignaciones
  where semana_id = new.semana_id and personal_id = new.personal_id and tipo <> 'descanso';
  if v_total > v_lim + 0.01 then
    raise exception 'TOPE_HORAS: % quedaría con % h y su tope es de % h a la semana. Solo Recursos humanos puede autorizar más horas.',
      v_nombre, trim(to_char(v_total, 'FM990.##')), trim(to_char(v_lim, 'FM990.##'));
  end if;
  return null;
end;
$$;
revoke execute on function public.horario_asig_tope() from public, anon, authenticated;
drop trigger if exists horario_asig_tope on public.horario_asignaciones;
create trigger horario_asig_tope after insert or update on public.horario_asignaciones
  for each row execute function public.horario_asig_tope();

notify pgrst, 'reload schema';
select 'disparador del tope' as que, count(*)::text as valor from pg_trigger where tgname = 'horario_asig_tope'
union all select 'autorizaciones', count(*)::text from public.horario_tope_autorizaciones;
