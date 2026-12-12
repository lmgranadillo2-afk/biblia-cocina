-- PRUEBA DE SEGURIDAD DE EVENTOS (12 dic 2026). NO CAMBIA NADA: todo se deshace al final
-- (no quedan eventos de prueba, ni historial, ni mensajes en el chat).
-- Se hace pasar por cada usuario e intenta ver y cambiar lo que no debe:
--   A = eventosgrupojunin, B = el otro usuario de Eventos, R = alguien de un restaurante, y un visitante sin sesión.
-- Al final sale una tabla con OK / FALLA por prueba.
drop table if exists pg_temp.prueba_eventos;
create temp table prueba_eventos (n serial, prueba text, resultado text, detalle text);

do $$
declare
  uA uuid; uB uuid; uR uuid; eA uuid; eAconf boolean; rest uuid; evLoc uuid; eB uuid;
  nomB text; x_by uuid; x_enc text; x_mot text; x_inv int; n int; c int; ok boolean; err text;
  res text[] := '{}';
begin
  -- Datos (como administrador de la base)
  select u.id into uA from auth.users u where lower(u.email) = 'eventosgrupojunin@cantinadossantos.com';
  select p.id, coalesce(nullif(trim(p.name), ''), u.email) into uB, nomB
    from public.profiles p join auth.users u on u.id = p.id
    where p.edita_seguimiento_eventos and not coalesce(p.is_super_admin, false) and p.id is distinct from uA limit 1;
  select e.id, coalesce(e.estado = 'confirmado', false), e.restaurante_id into eA, eAconf, rest
    from public.costeo_eventos e where e.created_by = uA and e.restaurante_id is not null
    order by (e.estado = 'confirmado') desc nulls last, e.fecha desc nulls last limit 1;
  select ul.user_id into uR from public.user_locations ul join public.profiles p on p.id = ul.user_id
    where ul.location_id = rest and not coalesce(p.is_super_admin, false)
      and not coalesce(p.edita_seguimiento_eventos, false) and not coalesce(p.es_informes, false) limit 1;
  select id into evLoc from public.locations where slug = 'eventos';

  if uA is null or uB is null or eA is null then
    insert into prueba_eventos (prueba, resultado, detalle) values ('Datos para la prueba', 'FALLA',
      'Falta: ' || concat_ws(', ', case when uA is null then 'usuario eventosgrupojunin' end,
        case when uB is null then 'segundo usuario de Eventos (con Eventos (edita) marcado)' end,
        case when eA is null then 'un evento de eventosgrupojunin con restaurante' end));
    return;
  end if;
  res := res || format('Datos|INFO|Evento de A usado: %s (confirmado: %s). Usuario de restaurante: %s', eA, eAconf, coalesce(uR::text, 'no hay'));

  begin  -- ======== todo lo de aquí adentro se deshace al final ========

    -- ---------- Como B (el otro usuario de Eventos) ----------
    perform set_config('request.jwt.claim.sub', uB::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', uB, 'role', 'authenticated')::text, true);
    execute 'set local role authenticated';

    begin
      insert into public.costeo_eventos (nombre, restaurante_id, location_id, encargado, created_by, estado)
      values ('PRUEBA SEGURIDAD', rest, evLoc, 'Otra persona', uA, 'pendiente')
      returning id, created_by, encargado into eB, x_by, x_enc;
      res := res || format('B crea evento poniendo a OTRO como responsable y dueño|%s|Quedó dueño=%s, responsable=%s',
        case when x_by = uB and x_enc = nomB then 'OK' else 'FALLA' end,
        case when x_by = uB then 'B (sesión)' else 'otro' end, x_enc);
    exception when others then res := res || ('B crea evento|FALLA|No pudo crear: ' || sqlerrm);
    end;

    select count(*) into c from public.costeo_eventos where created_by = uA;
    res := res || format('B NO ve los eventos de A|%s|Ve %s', case when c = 0 then 'OK' else 'FALLA' end, c);

    begin
      update public.costeo_eventos set nombre = nombre || ' HACKEADO', cambio_motivo = 'x' where id = eA;
      get diagnostics n = row_count;
      res := res || format('B NO edita un evento de A|%s|Filas cambiadas: %s', case when n = 0 then 'OK' else 'FALLA' end, n);
    exception when others then res := res || ('B NO edita un evento de A|OK|Bloqueado: ' || sqlerrm);
    end;

    begin
      delete from public.costeo_eventos where id = eA;
      get diagnostics n = row_count;
      res := res || format('B NO borra un evento de A|%s|Filas borradas: %s', case when n = 0 then 'OK' else 'FALLA' end, n);
    exception when others then res := res || ('B NO borra un evento de A|OK|Bloqueado: ' || sqlerrm);
    end;

    select count(*) into c from public.eventos_seguimiento where evento_id = eA;
    res := res || format('B NO ve el seguimiento comercial de A|%s|Ve %s', case when c = 0 then 'OK' else 'FALLA' end, c);
    select count(*) into c from public.eventos_actas where evento_id = eA;
    res := res || format('B NO ve las actas de A|%s|Ve %s', case when c = 0 then 'OK' else 'FALLA' end, c);
    select count(*) into c from public.eventos_cambios where evento_id = eA;
    res := res || format('B NO ve el historial de A|%s|Ve %s', case when c = 0 then 'OK' else 'FALLA' end, c);

    begin
      update public.profiles set is_super_admin = true where id = uB;
      get diagnostics n = row_count;
      res := res || format('B NO se hace super admin|%s|Filas: %s', case when n = 0 then 'OK' else 'FALLA' end, n);
    exception when others then res := res || ('B NO se hace super admin|OK|Bloqueado: ' || sqlerrm);
    end;

    -- ---------- Como A (eventosgrupojunin) ----------
    perform set_config('request.jwt.claim.sub', uA::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', uA, 'role', 'authenticated')::text, true);

    select count(*) into c from public.costeo_eventos where id = eB;
    res := res || format('A NO ve el evento de B|%s|Ve %s', case when c = 0 then 'OK' else 'FALLA' end, c);
    select count(*) into c from public.costeo_eventos where id = eA;
    res := res || format('A SÍ ve su propio evento|%s|Ve %s', case when c = 1 then 'OK' else 'FALLA' end, c);

    if eAconf then
      begin
        update public.costeo_eventos set invitados = invitados + 1 where id = eA;
        res := res || 'A cambia evento CONFIRMADO sin motivo → debe bloquear|FALLA|Se guardó sin motivo';
      exception when others then
        res := res || format('A cambia evento CONFIRMADO sin motivo → debe bloquear|%s|%s',
          case when sqlerrm ilike '%motivo%' then 'OK' else 'FALLA' end, sqlerrm);
      end;

      begin
        update public.costeo_eventos set invitados = invitados + 1, cambio_motivo = 'Prueba de seguridad' where id = eA;
        get diagnostics n = row_count;
        select cambio_motivo into x_mot from public.costeo_eventos where id = eA;
        select count(*) into c from public.eventos_cambios where evento_id = eA and motivo = 'Prueba de seguridad' and campo = 'invitados';
        res := res || format('A cambia evento CONFIRMADO con motivo → guarda e historial|%s|Filas: %s, en historial: %s',
          case when n = 1 and c = 1 and x_mot is null then 'OK' else 'FALLA' end, n, c);
      exception when others then res := res || ('A cambia evento CONFIRMADO con motivo|FALLA|' || sqlerrm);
      end;

      begin
        delete from public.costeo_eventos where id = eA;
        get diagnostics n = row_count;
        res := res || format('A NO borra su evento CONFIRMADO|%s|Filas borradas: %s', case when n = 0 then 'OK' else 'FALLA' end, n);
      exception when others then res := res || ('A NO borra su evento CONFIRMADO|OK|Bloqueado: ' || sqlerrm);
      end;
    else
      res := res || 'Pruebas de evento confirmado|INFO|A no tiene eventos confirmados con restaurante: no se probaron';
    end if;

    begin
      update public.costeo_eventos set encargado = 'Otra persona', created_by = uB, cambio_motivo = 'Prueba' where id = eA;
      select created_by, encargado into x_by, x_enc from public.costeo_eventos where id = eA;
      res := res || format('A NO cambia el responsable ni el dueño|%s|Dueño sigue siendo A: %s, responsable: %s',
        case when x_by = uA and x_enc <> 'Otra persona' then 'OK' else 'FALLA' end, x_by = uA, x_enc);
    exception when others then res := res || ('A NO cambia el responsable ni el dueño|OK|Bloqueado: ' || sqlerrm);
    end;

    begin
      insert into public.eventos_cambios (evento_id, campo, antes, despues, usuario_nombre) values (eA, 'falso', '1', '2', 'Falso');
      res := res || 'A NO escribe historial falso|FALLA|Pudo insertar';
    exception when others then res := res || ('A NO escribe historial falso|OK|Bloqueado: ' || sqlerrm);
    end;
    begin
      delete from public.eventos_cambios where evento_id = eA;
      get diagnostics n = row_count;
      res := res || format('A NO borra el historial|%s|Filas borradas: %s', case when n = 0 then 'OK' else 'FALLA' end, n);
    exception when others then res := res || ('A NO borra el historial|OK|Bloqueado: ' || sqlerrm);
    end;

    -- ---------- Como R (usuario del restaurante del evento) ----------
    if uR is not null then
      perform set_config('request.jwt.claim.sub', uR::text, true);
      perform set_config('request.jwt.claims', json_build_object('sub', uR, 'role', 'authenticated')::text, true);
      select count(*) into c from public.costeo_eventos where id = eA;
      res := res || format('Restaurante SÍ ve el evento de su punto|%s|Ve %s', case when c = 1 then 'OK' else 'FALLA' end, c);
      begin
        update public.costeo_eventos set nombre = nombre || ' X', cambio_motivo = 'x' where id = eA;
        get diagnostics n = row_count;
        res := res || format('Restaurante NO edita eventos|%s|Filas: %s', case when n = 0 then 'OK' else 'FALLA' end, n);
      exception when others then res := res || ('Restaurante NO edita eventos|OK|Bloqueado: ' || sqlerrm);
      end;
      begin
        insert into public.costeo_eventos (nombre, restaurante_id, location_id, estado) values ('PRUEBA R', rest, rest, 'pendiente');
        res := res || 'Restaurante NO crea eventos|FALLA|Pudo crear';
      exception when others then res := res || ('Restaurante NO crea eventos|OK|Bloqueado: ' || sqlerrm);
      end;
      select count(*) into c from public.eventos_seguimiento where evento_id = eA;
      res := res || format('Restaurante NO ve el seguimiento comercial|%s|Ve %s', case when c = 0 then 'OK' else 'FALLA' end, c);
      select count(*) into c from public.costeo_eventos where id = eB;
      res := res || format('Restaurante ve el evento de B en su punto (esperado)|%s|Ve %s', case when c = 1 then 'OK' else 'FALLA' end, c);
    else
      res := res || 'Pruebas de restaurante|INFO|No hay usuario de restaurante para ese punto: no se probaron';
    end if;

    -- ---------- Visitante sin sesión ----------
    execute 'reset role';
    perform set_config('request.jwt.claim.sub', '', true);
    perform set_config('request.jwt.claims', '{"role":"anon"}', true);
    execute 'set local role anon';
    begin
      select count(*) into c from public.costeo_eventos;
      res := res || format('Sin sesión NO ve eventos|%s|Ve %s', case when c = 0 then 'OK' else 'FALLA' end, c);
    exception when others then res := res || ('Sin sesión NO ve eventos|OK|Bloqueado: ' || sqlerrm);
    end;
    begin
      select count(*) into c from public.eventos_cambios;
      res := res || format('Sin sesión NO ve historial|%s|Ve %s', case when c = 0 then 'OK' else 'FALLA' end, c);
    exception when others then res := res || ('Sin sesión NO ve historial|OK|Bloqueado: ' || sqlerrm);
    end;

    raise exception 'FIN_PRUEBA';   -- deshace todo lo anterior
  exception when others then
    if sqlerrm <> 'FIN_PRUEBA' then res := res || ('Error inesperado|FALLA|' || sqlerrm); end if;
  end;

  insert into prueba_eventos (prueba, resultado, detalle)
  select split_part(r, '|', 1), split_part(r, '|', 2), substr(r, length(split_part(r, '|', 1)) + length(split_part(r, '|', 2)) + 3)
  from unnest(res) r;
end $$;

select n, prueba, resultado, detalle from prueba_eventos order by n;
