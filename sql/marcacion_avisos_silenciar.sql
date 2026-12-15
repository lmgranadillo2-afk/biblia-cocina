-- Dejar de recibir los avisos de marcación ("no ha marcado entrada/salida", cierres y resumen diario) por persona.
-- Se apaga para el chef ejecutivo (super admin). Los líderes y directores los siguen recibiendo.
-- Para volver a recibirlos: update public.profiles set avisos_marcacion = true where is_super_admin;

alter table public.profiles add column if not exists avisos_marcacion boolean not null default true;

-- Todos los avisos pasan por aquí: si la persona los apagó, no se le manda nada.
create or replace function public.horario_aviso_chat(p_user uuid, p_lugar text, p_texto text)
returns void language plpgsql security definer set search_path = public as $$
declare v_conv uuid;
begin
  if exists (select 1 from public.profiles where id = p_user and not avisos_marcacion) then return; end if;
  insert into public.chat_conversaciones (tipo, usuario_a) values ('avisos', p_user)
  on conflict (usuario_a) where tipo = 'avisos' do nothing;
  select id into v_conv from public.chat_conversaciones where tipo = 'avisos' and usuario_a = p_user;
  insert into public.chat_mensajes (conversacion_id, autor_id, autor_nombre, autor_area, texto)
  values (v_conv, null, 'Avisos de marcación', p_lugar, left(p_texto, 4000));
end;
$$;
revoke execute on function public.horario_aviso_chat(uuid, text, text) from public, anon, authenticated;

-- Apagarlos para el chef ejecutivo; muestra a quién se le apagaron.
update public.profiles set avisos_marcacion = false where is_super_admin returning name, cargo;
