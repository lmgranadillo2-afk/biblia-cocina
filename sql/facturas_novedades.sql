-- Facturas: revisión de la factura y NOVEDADES (decisiones de Miguel, 11 dic 2026).
-- 1) CUFE (del QR de la DIAN) y "verificacion" (lo que revisó la app al subirla: IA, QR, proveedor del pedido,
--    productos que leyó la IA).
-- 2) Novedades por factura: "Faltó producto" o "Devolución", con producto, cantidad, valor, nota y foto opcional.
--    Quedan ABIERTAS hasta que un admin del área, el usuario de Facturas o un super admin la marca RESUELTA con nota.
--    Al crearla se avisa por chat directo a los admin del área y a los usuarios de Facturas.
-- Correr una vez en Supabase (Junín Operaciones) > SQL Editor > New query > Run. No borra datos.

alter table public.facturas add column if not exists cufe text;
alter table public.facturas add column if not exists verificacion jsonb;
create index if not exists facturas_cufe_idx on public.facturas(cufe);

create table if not exists public.facturas_novedades (
  id uuid primary key default gen_random_uuid(),
  factura_id uuid not null references public.facturas(id) on delete cascade,
  area_id uuid not null references public.areas(id),
  tipo text not null check (tipo in ('falto', 'devolucion')),
  producto text not null,
  ingredient_code text,
  cantidad numeric,
  unidad text,
  valor numeric,
  nota text,
  foto_path text,
  estado text not null default 'abierta' check (estado in ('abierta', 'resuelta')),
  created_by uuid references auth.users(id) default auth.uid(),
  creado_por_nombre text,
  created_at timestamptz not null default now(),
  resuelta_por text,
  resuelta_at timestamptz,
  resolucion text
);
create index if not exists facturas_novedades_factura_idx on public.facturas_novedades(factura_id);
create index if not exists facturas_novedades_abiertas_idx on public.facturas_novedades(area_id) where estado = 'abierta';

alter table public.facturas_novedades enable row level security;

-- Ven y crean: quien ve la factura (Facturas o acceso al área). El área tiene que ser la de la factura.
drop policy if exists facturas_novedades_select on public.facturas_novedades;
create policy facturas_novedades_select on public.facturas_novedades for select to authenticated
  using (public.es_facturas() or public.has_area_access(area_id));
drop policy if exists facturas_novedades_insert on public.facturas_novedades;
create policy facturas_novedades_insert on public.facturas_novedades for insert to authenticated
  with check ((public.es_facturas() or public.has_area_access(area_id))
              and estado = 'abierta'
              and area_id = (select f.area_id from public.facturas f where f.id = factura_id));
-- Nadie la cambia directo: se resuelve con la RPC. Borrar: solo super admin (o se borra con la factura).
drop policy if exists facturas_novedades_delete on public.facturas_novedades;
create policy facturas_novedades_delete on public.facturas_novedades for delete to authenticated
  using (public.is_super_admin());

-- ¿Puede resolver novedades de esta área?
create or replace function public.factura_novedad_puede_resolver(p_area uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select public.is_super_admin() or public.es_facturas()
      or exists (select 1 from public.profiles p where p.id = auth.uid() and p.role = 'admin') and public.has_area_access(p_area);
$$;
revoke execute on function public.factura_novedad_puede_resolver(uuid) from public, anon;
grant execute on function public.factura_novedad_puede_resolver(uuid) to authenticated;

create or replace function public.factura_novedad_resolver(p_id uuid, p_nota text)
returns void language plpgsql security definer set search_path = public as $$
declare n public.facturas_novedades; v_nota text := nullif(btrim(p_nota), '');
begin
  select * into n from public.facturas_novedades where id = p_id;
  if not found then raise exception 'Novedad no encontrada'; end if;
  if not public.factura_novedad_puede_resolver(n.area_id) then raise exception 'Solo un admin del área o Facturas puede resolverla'; end if;
  if v_nota is null then raise exception 'Escribe cómo se resolvió (ej. llegó la nota crédito)'; end if;
  update public.facturas_novedades set estado = 'resuelta', resolucion = v_nota, resuelta_at = now(),
    resuelta_por = public.nombre_usuario_actual() where id = p_id;
end $$;
revoke execute on function public.factura_novedad_resolver(uuid, text) from public, anon;
grant execute on function public.factura_novedad_resolver(uuid, text) to authenticated;

-- Aviso por chat directo a los admin del área y a los usuarios de Facturas (no a quien la escribe).
create or replace function public.factura_novedad_avisar(p_id uuid)
returns int language plpgsql security definer set search_path = public as $$
declare n public.facturas_novedades; f public.facturas; v_dest uuid; v_conv uuid; v_n int := 0; v_lugar text; v_texto text;
begin
  select * into n from public.facturas_novedades where id = p_id;
  if not found or auth.uid() is null or n.created_by is distinct from auth.uid() then return 0; end if;
  select * into f from public.facturas where id = n.factura_id;
  select l.name || ' · ' || a.name into v_lugar from public.areas a join public.locations l on l.id = a.location_id where a.id = n.area_id;
  v_texto := 'Novedad en factura' || coalesce(' ' || f.numero_factura, '') || coalesce(' de ' || f.proveedor, '') || ' (' || coalesce(v_lugar, '') || '): '
    || case n.tipo when 'falto' then 'FALTÓ' else 'DEVOLUCIÓN' end || ' ' || n.producto
    || coalesce(' · ' || trim(to_char(n.cantidad, 'FM999999990.###')) || coalesce(' ' || n.unidad, ''), '')
    || coalesce(E'\nNota: ' || n.nota, '') || E'\nRevísala en Facturas.';
  for v_dest in
    select distinct p.id from public.profiles p
    where p.id <> auth.uid() and (
      p.es_facturas
      or ((p.role = 'admin' or p.is_super_admin) and exists (select 1 from public.user_areas ua where ua.user_id = p.id and ua.area_id = n.area_id)))
  loop
    insert into public.chat_conversaciones (tipo, usuario_a, usuario_b)
    values ('directo', least(auth.uid(), v_dest), greatest(auth.uid(), v_dest))
    on conflict (usuario_a, usuario_b) where tipo = 'directo' do nothing;
    select id into v_conv from public.chat_conversaciones
    where tipo = 'directo' and usuario_a = least(auth.uid(), v_dest) and usuario_b = greatest(auth.uid(), v_dest);
    insert into public.chat_mensajes (conversacion_id, autor_nombre, autor_area, texto)
    values (v_conv, public.nombre_usuario_actual(), v_lugar, v_texto);
    v_n := v_n + 1;
  end loop;
  return v_n;
end $$;
revoke execute on function public.factura_novedad_avisar(uuid) from public, anon;
grant execute on function public.factura_novedad_avisar(uuid) to authenticated;

-- Informes (solo lectura), igual que las facturas.
do $$ begin
  if exists (select 1 from pg_proc where proname = 'es_informes') then
    execute 'drop policy if exists informes_ver on public.facturas_novedades';
    execute 'create policy informes_ver on public.facturas_novedades for select to authenticated using (public.es_informes())';
  end if;
end $$;

notify pgrst, 'reload schema';
