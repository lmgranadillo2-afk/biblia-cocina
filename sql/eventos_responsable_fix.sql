-- Arreglo de la prueba de seguridad (12 dic 2026, prueba 15): en eventos viejos con el responsable vacío se podía
-- escribir cualquier nombre. Ahora el responsable siempre es el dueño (created_by), y se llenan los vacíos.
-- No borra datos. Se puede correr más de una vez.

create or replace function public.eventos_responsable()
returns trigger language plpgsql security definer set search_path = public as $$
declare nombre_dueno text;
begin
  if tg_op = 'INSERT' then
    if auth.uid() is not null then
      new.created_by := auth.uid();
      new.encargado := public.usuario_nombre_actual();
    end if;
    if coalesce(trim(new.encargado), '') = '' then raise exception 'El evento necesita un responsable'; end if;
    return new;
  end if;
  -- UPDATE: el dueño solo lo cambia el super admin; el responsable sigue al dueño.
  if not (public.is_super_admin() and new.created_by is not null) then new.created_by := old.created_by; end if;
  if new.created_by is distinct from old.created_by or coalesce(trim(old.encargado), '') = '' then
    nombre_dueno := coalesce((select nullif(trim(name), '') from public.profiles where id = new.created_by),
                             (select email from auth.users where id = new.created_by));
    new.encargado := coalesce(nombre_dueno, old.encargado);
  else
    new.encargado := old.encargado;
  end if;
  return new;
end;
$$;

-- Llenar responsables vacíos con el nombre del dueño (sin pasar por los triggers ni el historial).
begin;
alter table public.costeo_eventos disable trigger eventos_a_responsable;
alter table public.costeo_eventos disable trigger eventos_registrar_cambios;
update public.costeo_eventos e
set encargado = coalesce(nullif(trim(p.name), ''), u.email)
from auth.users u left join public.profiles p on p.id = u.id
where u.id = e.created_by and coalesce(trim(e.encargado), '') = '';
alter table public.costeo_eventos enable trigger eventos_registrar_cambios;
alter table public.costeo_eventos enable trigger eventos_a_responsable;
commit;

-- Revisión: debe dar 0 (eventos con dueño y sin responsable).
select count(*) as sin_responsable from public.costeo_eventos where created_by is not null and coalesce(trim(encargado), '') = '';
