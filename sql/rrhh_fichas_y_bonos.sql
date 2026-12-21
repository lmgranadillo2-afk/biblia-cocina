-- Ficha de RRHH por persona y bonos mensuales (decisiones de Miguel, 21 dic 2026). Se puede correr más de una vez; no
-- borra nada. Correr DESPUÉS de sql/nomina_aprobacion_y_salarios.sql.
--
-- 1) rrhh_fichas: hoja de vida de cada persona de Horarios (documento, EPS, fondo, ARL, nacimiento, RH, contacto, banco…).
--    SOLO la ven y editan Recursos humanos y super admin (ni el admin del área ni el líder). Datos personales y sensibles
--    (Ley 1581): la autorización firmada la maneja la empresa por fuera de la app.
-- 2) nomina_bonos: bono mensual NO salarial por persona, con fecha (1 o 16) e historial, como los salarios. Todos los bonos
--    del grupo se pagan el día 5 de cada mes: van en la quincena del 16 al fin de mes (la que se paga el 5).

create table if not exists public.rrhh_fichas (
  personal_id uuid primary key references public.horario_personal(id) on delete cascade,
  nombre_completo text,
  tipo_documento text,          -- CC, PPT, CE, PEP, TI, PA
  fecha_expedicion date,
  lugar_expedicion text,
  fecha_nacimiento date,
  genero text,
  rh text,
  estado_civil text,
  hijos smallint check (hijos is null or hijos between 0 and 20),
  correo text,
  celular text,
  direccion text,
  contacto_nombre text,
  contacto_celular text,
  eps text,
  fondo_pension text,
  riesgo_arl text,
  banco text,
  cuenta_bancaria text,         -- la digita RRHH en la app
  notas text,
  actualizado_por text,
  updated_at timestamptz not null default now()
);
alter table public.rrhh_fichas enable row level security;
drop policy if exists rrhh_fichas_ver on public.rrhh_fichas;
create policy rrhh_fichas_ver on public.rrhh_fichas for select to authenticated using (public.es_rrhh() or public.is_super_admin());
drop policy if exists rrhh_fichas_crear on public.rrhh_fichas;
create policy rrhh_fichas_crear on public.rrhh_fichas for insert to authenticated with check (public.es_rrhh() or public.is_super_admin());
drop policy if exists rrhh_fichas_editar on public.rrhh_fichas;
create policy rrhh_fichas_editar on public.rrhh_fichas for update to authenticated
  using (public.es_rrhh() or public.is_super_admin()) with check (public.es_rrhh() or public.is_super_admin());
-- Sin política de borrar: la ficha se va sola si se borra la persona.

create or replace function public.rrhh_fichas_quien()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  new.updated_at := now();
  if auth.uid() is not null then new.actualizado_por := public.nombre_usuario_actual(); end if;
  return new;
end;
$$;
revoke execute on function public.rrhh_fichas_quien() from public, anon, authenticated;
drop trigger if exists rrhh_fichas_quien on public.rrhh_fichas;
create trigger rrhh_fichas_quien before insert or update on public.rrhh_fichas for each row execute function public.rrhh_fichas_quien();

create table if not exists public.nomina_bonos (
  id uuid primary key default gen_random_uuid(),
  personal_id uuid not null references public.horario_personal(id) on delete cascade,
  area_id uuid not null references public.areas(id) on delete cascade,
  bono numeric(12,0) not null check (bono >= 0),   -- 0 = desde esa fecha ya no tiene bono
  vigente_desde date not null check (extract(day from vigente_desde) in (1, 16)),
  cargado_por text,
  created_at timestamptz not null default now(),
  unique (personal_id, vigente_desde)
);
create index if not exists nomina_bonos_area_idx on public.nomina_bonos (area_id, vigente_desde);
alter table public.nomina_bonos enable row level security;
drop policy if exists nomina_bonos_ver on public.nomina_bonos;
create policy nomina_bonos_ver on public.nomina_bonos for select to authenticated using (public.nomina_puede_salarios(area_id));
-- Nadie escribe directo: se usa nomina_bono_guardar.

create or replace function public.nomina_bono_guardar(p_personal uuid, p_bono numeric, p_desde date)
returns void language plpgsql security definer set search_path = public as $$
declare v_area uuid;
begin
  select area_id into v_area from public.horario_personal where id = p_personal;
  if v_area is null then raise exception 'No encontré a esa persona'; end if;
  if not public.nomina_puede_salarios(v_area) then raise exception 'Solo admin, Recursos humanos o super admin cambian bonos'; end if;
  if p_desde is null or extract(day from p_desde) not in (1, 16) then raise exception 'El bono arranca el 1 o el 16 de un mes'; end if;
  if coalesce(p_bono, -1) < 0 then raise exception 'Escribe el bono en pesos (0 = sin bono)'; end if;
  if exists (select 1 from public.nomina_aprobaciones a where a.area_id = v_area and a.estado = 'aprobada' and a.desde >= p_desde) then
    raise exception 'Hay nómina aprobada desde esa fecha: el bono nuevo debe arrancar después de la última quincena aprobada';
  end if;
  insert into public.nomina_bonos (personal_id, area_id, bono, vigente_desde, cargado_por)
  values (p_personal, v_area, round(p_bono), p_desde, public.nombre_usuario_actual())
  on conflict (personal_id, vigente_desde) do update set bono = excluded.bono, cargado_por = excluded.cargado_por, created_at = now();
end;
$$;
revoke execute on function public.nomina_bono_guardar(uuid, numeric, date) from public, anon;
grant execute on function public.nomina_bono_guardar(uuid, numeric, date) to authenticated, service_role;

notify pgrst, 'reload schema';
select 'fichas de RRHH' as que, count(*)::text as valor from public.rrhh_fichas
union all select 'bonos cargados', count(*)::text from public.nomina_bonos;
