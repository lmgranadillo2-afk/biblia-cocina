-- Subida automática al salario mínimo (decisión de Miguel, 17 dic 2026). Se puede correr más de una vez; no borra datos
-- existentes. Correr DESPUÉS de sql/nomina_aprobacion_y_salarios.sql.
-- Cuando RRHH guarda (o corrige) el mínimo de un año en nomina_valores_anio, la base sube sola, desde esa fecha, a todos
-- los activos que ganaban el mínimo anterior o más, pero menos que el nuevo. No toca a quien ganaba menos que el mínimo
-- anterior (medio tiempo) ni los demás salarios. Avisa por chat a los super admin con la lista.
-- Si la fecha no es 1 o 16, el salario nuevo arranca el siguiente 1 o 16. No se toca un área con nómina aprobada desde esa fecha.

create or replace function public.nomina_fecha_quincena(p date)
returns date language sql immutable as $$
  select case when extract(day from p) = 1 or extract(day from p) = 16 then p
              when extract(day from p) < 16 then make_date(extract(year from p)::int, extract(month from p)::int, 16)
              else (date_trunc('month', p) + interval '1 month')::date end;
$$;

create or replace function public.nomina_valores_minimo()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_fecha date; v_ant numeric; v_nuevo numeric; f record; v_lista text := ''; v_n int := 0; v_dest uuid; v_conv uuid; v_quien text;
begin
  v_quien := public.nombre_usuario_actual();
  if TG_OP = 'DELETE' then
    -- Se quitó un mínimo que no había empezado: se quitan las subidas automáticas que dependían de él.
    delete from public.nomina_salarios
    where vigente_desde = public.nomina_fecha_quincena(old.vigente_desde) and salario = old.smmlv and cargado_por like '%(nuevo mínimo)%'
      and not exists (select 1 from public.nomina_aprobaciones a where a.area_id = nomina_salarios.area_id and a.estado = 'aprobada' and a.hasta >= nomina_salarios.vigente_desde);
    return old;
  end if;
  v_fecha := public.nomina_fecha_quincena(new.vigente_desde);
  v_nuevo := new.smmlv;
  select smmlv into v_ant from public.nomina_valores_anio where vigente_desde < new.vigente_desde order by vigente_desde desc limit 1;
  if v_ant is null then return new; end if;
  -- Corrección del valor: las subidas automáticas hechas con el valor anterior pasan al nuevo.
  if TG_OP = 'UPDATE' and old.smmlv is distinct from new.smmlv then
    update public.nomina_salarios set salario = v_nuevo, cargado_por = v_quien || ' (nuevo mínimo)', created_at = now()
    where vigente_desde = v_fecha and salario = old.smmlv and cargado_por like '%(nuevo mínimo)%'
      and not exists (select 1 from public.nomina_aprobaciones a where a.area_id = nomina_salarios.area_id and a.estado = 'aprobada' and a.desde >= v_fecha);
  end if;
  for f in
    select l.name as punto, a.name as area, p.id, p.area_id, p.nombre, s.salario
    from public.horario_personal p join public.areas a on a.id = p.area_id join public.locations l on l.id = a.location_id
    join lateral (select x.salario from public.nomina_salarios x where x.personal_id = p.id and x.vigente_desde < v_fecha
                  order by x.vigente_desde desc limit 1) s on true
    where p.activo and s.salario >= v_ant and s.salario < v_nuevo
      and not exists (select 1 from public.nomina_salarios y where y.personal_id = p.id and y.vigente_desde >= v_fecha)
      and not exists (select 1 from public.nomina_aprobaciones ap where ap.area_id = p.area_id and ap.estado = 'aprobada' and ap.desde >= v_fecha)
    order by 1, 2, 5
  loop
    insert into public.nomina_salarios (personal_id, area_id, salario, vigente_desde, cargado_por)
    values (f.id, f.area_id, v_nuevo, v_fecha, v_quien || ' (nuevo mínimo)')
    on conflict (personal_id, vigente_desde) do nothing;
    perform public.nomina_salario_sincronizar(f.id);
    v_n := v_n + 1;
    if v_n <= 60 then v_lista := v_lista || E'\n· ' || f.punto || ' · ' || f.area || ' · ' || f.nombre || ' (' || to_char(f.salario, 'FM999G999G999') || ')'; end if;
  end loop;
  if v_n > 60 then v_lista := v_lista || E'\n… y ' || (v_n - 60) || ' más'; end if;
  -- Aviso por chat a los super admin (RRHH no tiene chat: lo ve en la app al guardar).
  if v_n > 0 and auth.uid() is not null then
    for v_dest in select p.id from public.profiles p where p.is_super_admin and p.id <> auth.uid() loop
      insert into public.chat_conversaciones (tipo, usuario_a, usuario_b)
      values ('directo', least(auth.uid(), v_dest), greatest(auth.uid(), v_dest))
      on conflict (usuario_a, usuario_b) where tipo = 'directo' do nothing;
      select id into v_conv from public.chat_conversaciones
      where tipo = 'directo' and usuario_a = least(auth.uid(), v_dest) and usuario_b = greatest(auth.uid(), v_dest);
      insert into public.chat_mensajes (conversacion_id, autor_nombre, autor_area, texto)
      values (v_conv, v_quien, 'Nómina', 'Salario mínimo ' || to_char(v_nuevo, 'FM999G999G999') || ' desde el ' || to_char(v_fecha, 'DD/MM/YYYY')
        || ': ' || v_n || ' persona' || case when v_n > 1 then 's subieron' else ' subió' end || ' al mínimo nuevo.' || v_lista);
    end loop;
  end if;
  return new;
end;
$$;
revoke execute on function public.nomina_valores_minimo() from public, anon, authenticated;
drop trigger if exists nomina_valores_minimo on public.nomina_valores_anio;
create trigger nomina_valores_minimo after insert or update or delete on public.nomina_valores_anio
  for each row execute function public.nomina_valores_minimo();

-- El botón "Subir al mínimo" (por si hace falta repetirlo) también sube a quienes estaban entre el mínimo anterior y el nuevo.
create or replace function public.nomina_subir_minimo(p_desde date, p_aplicar boolean)
returns table (punto text, area text, nombre text, salario_actual numeric, salario_nuevo numeric)
language plpgsql security definer set search_path = public as $$
declare v_nuevo numeric; v_ant numeric; v_fecha date := public.nomina_fecha_quincena(p_desde); f record;
begin
  if not (public.is_super_admin() or public.es_rrhh()) then raise exception 'Solo Recursos humanos o super admin'; end if;
  select smmlv into v_nuevo from public.nomina_valores_anio where vigente_desde = p_desde;
  if v_nuevo is null then raise exception 'Primero carga el salario mínimo vigente desde %', p_desde; end if;
  select smmlv into v_ant from public.nomina_valores_anio where vigente_desde < p_desde order by vigente_desde desc limit 1;
  if v_ant is null then raise exception 'No hay un salario mínimo anterior para comparar'; end if;
  for f in
    select l.name::text as lp, a.name::text as la, p.id, p.area_id, p.nombre::text as ln, s.salario
    from public.horario_personal p join public.areas a on a.id = p.area_id join public.locations l on l.id = a.location_id
    join lateral (select x.salario from public.nomina_salarios x where x.personal_id = p.id and x.vigente_desde < v_fecha
                  order by x.vigente_desde desc limit 1) s on true
    where p.activo and s.salario >= v_ant and s.salario < v_nuevo
      and not exists (select 1 from public.nomina_salarios y where y.personal_id = p.id and y.vigente_desde >= v_fecha)
      and not exists (select 1 from public.nomina_aprobaciones ap where ap.area_id = p.area_id and ap.estado = 'aprobada' and ap.desde >= v_fecha)
    order by 1, 2, 5
  loop
    punto := f.lp; area := f.la; nombre := f.ln; salario_actual := f.salario; salario_nuevo := v_nuevo;
    if p_aplicar then
      insert into public.nomina_salarios (personal_id, area_id, salario, vigente_desde, cargado_por)
      values (f.id, f.area_id, v_nuevo, v_fecha, public.nombre_usuario_actual() || ' (nuevo mínimo)')
      on conflict (personal_id, vigente_desde) do nothing;
      perform public.nomina_salario_sincronizar(f.id);
    end if;
    return next;
  end loop;
end;
$$;
revoke execute on function public.nomina_subir_minimo(date, boolean) from public, anon;
grant execute on function public.nomina_subir_minimo(date, boolean) to authenticated, service_role;

notify pgrst, 'reload schema';
select 'disparador del mínimo' as que, count(*)::text as valor from pg_trigger where tgname = 'nomina_valores_minimo';
