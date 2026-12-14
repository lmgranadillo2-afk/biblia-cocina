-- Facturas por correo (decisión de Miguel, 14 dic 2026; como Kumo): un script de Google en cada Gmail de facturación
-- manda el XML y el PDF de cada factura electrónica a la función facturas-correo-recibir, que lee el XML oficial de la DIAN.
-- La factura del correo se une SOLA con la foto que sube la sede (por CUFE, o por número de factura en el mismo punto).
-- Solo desde el 14 dic 2026 (no se traen las viejas). No borra datos. Se puede correr más de una vez.
-- Áreas (maqueta aprobada el 14 dic): la factura queda en el ÁREA DE QUIEN LA RECIBE (foto o botón Recibir). Mientras nadie
-- la recibe, sale "Por recibir" en las áreas a las que ese proveedor (NIT) ya ha surtido en esa sede; si es nuevo, en todas.

-- 1) Buzones: cada Gmail de facturación, su punto y una clave para el script (no se comparte con nadie más).
create table if not exists public.facturas_buzones (
  correo text primary key,
  location_id uuid not null references public.locations(id),
  token uuid not null default gen_random_uuid() unique,
  activo boolean not null default true,
  ultimo_envio timestamptz,
  created_at timestamptz not null default now()
);
alter table public.facturas_buzones enable row level security;
drop policy if exists facturas_buzones_ver on public.facturas_buzones;
create policy facturas_buzones_ver on public.facturas_buzones for select to authenticated using (public.is_super_admin());
revoke insert, update, delete on public.facturas_buzones from anon, authenticated;

-- 2) Facturas que llegaron por correo (datos del XML de la DIAN).
create table if not exists public.facturas_correo (
  id uuid primary key default gen_random_uuid(),
  location_id uuid not null references public.locations(id),
  correo text,
  gmail_id text,
  tipo text not null default 'factura',          -- factura | nota_credito | nota_debito
  cufe text not null unique,
  numero text,
  nit_emisor text,
  proveedor text,
  fecha date,
  subtotal numeric,
  iva numeric,
  total numeric,
  productos jsonb not null default '[]'::jsonb,   -- [{descripcion, cantidad, unidad, precio, total}]
  pdf_path text,
  xml_path text,
  factura_id uuid unique references public.facturas(id) on delete set null,
  unida_at timestamptz,
  area_id uuid references public.areas(id),        -- área que la recibió (null = por recibir)
  recibida_por uuid references auth.users(id),
  recibida_por_nombre text,
  recibida_en timestamptz,
  llego_at timestamptz not null default now()     -- cuándo llegó al correo
);

-- Qué áreas surte cada proveedor (NIT) en cada sede: lo aprende la app cada vez que un área recibe una factura.
create table if not exists public.facturas_proveedor_areas (
  location_id uuid not null references public.locations(id) on delete cascade,
  nit text not null,
  area_id uuid not null references public.areas(id) on delete cascade,
  ultimo_at timestamptz not null default now(),
  primary key (location_id, nit, area_id)
);
alter table public.facturas_proveedor_areas enable row level security;
drop policy if exists fpa_ver on public.facturas_proveedor_areas;
create policy fpa_ver on public.facturas_proveedor_areas for select to authenticated
  using (public.es_facturas() or public.is_super_admin() or public.has_location_access(location_id));
revoke insert, update, delete on public.facturas_proveedor_areas from anon, authenticated;

-- ¿Esta factura del correo está "por recibir" en esta área? (proveedor conocido: solo en sus áreas; nuevo: en todas)
create or replace function public.fac_correo_para_area(p_loc uuid, p_nit text, p_area uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.areas a where a.id = p_area and a.location_id = p_loc)
     and (not exists (select 1 from public.facturas_proveedor_areas r where r.location_id = p_loc and r.nit = p_nit)
          or exists (select 1 from public.facturas_proveedor_areas r where r.location_id = p_loc and r.nit = p_nit and r.area_id = p_area));
$$;
create index if not exists facturas_correo_loc_idx on public.facturas_correo(location_id, fecha desc);
create index if not exists facturas_correo_area_idx on public.facturas_correo(area_id);
create index if not exists facturas_correo_num_idx on public.facturas_correo(location_id, numero);
alter table public.facturas_correo enable row level security;

-- Ver: Facturas, super admin, admin de la sede; el área que la recibió; quien ve la foto unida; y, mientras está
-- por recibir, quien trabaja en un área donde le toca (fac_correo_para_area).
drop policy if exists facturas_correo_ver on public.facturas_correo;
create policy facturas_correo_ver on public.facturas_correo for select to authenticated
  using (
    public.es_facturas() or public.is_super_admin()
    or (public.is_admin() and public.has_location_access(location_id))
    or (area_id is not null and public.has_area_access(area_id))
    or (factura_id is not null and exists (select 1 from public.facturas f where f.id = facturas_correo.factura_id))
    or (area_id is null and factura_id is null and exists (
          select 1 from public.user_areas ua where ua.user_id = auth.uid()
            and public.fac_correo_para_area(facturas_correo.location_id, facturas_correo.nit_emisor, ua.area_id)))
  );
revoke insert, update, delete on public.facturas_correo from anon, authenticated;   -- solo la función y los triggers

-- 3) Archivos (PDF y XML) en un bucket privado: <location_id>/<AAAA-MM>/<cufe>.pdf|.xml
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('facturas-correo', 'facturas-correo', false, 10485760, array['application/pdf', 'application/xml', 'text/xml'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;
drop policy if exists facturas_correo_archivos_ver on storage.objects;
create policy facturas_correo_archivos_ver on storage.objects for select to authenticated
  using (bucket_id = 'facturas-correo'
         and exists (select 1 from public.facturas_correo fc where fc.pdf_path = storage.objects.name or fc.xml_path = storage.objects.name));

-- 4) Unir foto ↔ correo. Número "normalizado": solo letras y números en mayúscula (FEP-8378 = FEP8378).
create or replace function public.fac_num_norm(t text)
returns text language sql immutable as $$ select nullif(upper(regexp_replace(coalesce(t, ''), '[^0-9A-Za-z]', '', 'g')), ''); $$;

create or replace function public.fac_aprender(p_loc uuid, p_nit text, p_area uuid)
returns void language sql security definer set search_path = public as $$
  insert into public.facturas_proveedor_areas (location_id, nit, area_id) select p_loc, p_nit, p_area
  where p_loc is not null and coalesce(p_nit, '') <> '' and p_area is not null
  on conflict (location_id, nit, area_id) do update set ultimo_at = now();
$$;

-- Une y pasa a la foto los datos oficiales del correo (proveedor, número, total y CUFE).
create or replace function public.fac_unir(p_correo uuid, p_factura uuid)
returns void language plpgsql security definer set search_path = public as $$
declare c public.facturas_correo;
begin
  update public.facturas_correo fc set factura_id = p_factura, unida_at = now(),
    area_id = coalesce(fc.area_id, f.area_id),
    recibida_por = coalesce(fc.recibida_por, f.created_by),
    recibida_por_nombre = coalesce(fc.recibida_por_nombre, f.creado_por_nombre),
    recibida_en = coalesce(fc.recibida_en, f.created_at)
  from public.facturas f
  where fc.id = p_correo and fc.factura_id is null and f.id = p_factura returning fc.* into c;
  if c.id is null then return; end if;
  perform public.fac_aprender(c.location_id, c.nit_emisor, c.area_id);
  update public.facturas f set
    proveedor = coalesce(c.proveedor, f.proveedor),
    numero_factura = coalesce(c.numero, f.numero_factura),
    monto = coalesce(c.total, f.monto),
    cufe = c.cufe
  where f.id = p_factura;
end;
$$;

-- Busca pareja para una factura con foto: mismo CUFE; o mismo número en el mismo punto (y, si hay total, que no
-- difiera más de 2 %); o los mismos dígitos del número con el mismo total (la IA a veces no lee el prefijo).
create or replace function public.fac_buscar_correo(p_factura uuid)
returns uuid language sql stable security definer set search_path = public as $$
  select fc.id from public.facturas f
  join public.facturas_correo fc on fc.factura_id is null and (
       (f.cufe is not null and fc.cufe = f.cufe)
    or (fc.location_id = f.location_id and public.fac_num_norm(fc.numero) = public.fac_num_norm(f.numero_factura)
        and (f.monto is null or fc.total is null or abs(fc.total - f.monto) <= greatest(fc.total, f.monto) * 0.02))
    or (fc.location_id = f.location_id and f.monto is not null and fc.total is not null and abs(fc.total - f.monto) < 1
        and nullif(regexp_replace(coalesce(f.numero_factura, ''), '\D', '', 'g'), '') = regexp_replace(coalesce(fc.numero, ''), '\D', '', 'g')))
  where f.id = p_factura and not exists (select 1 from public.facturas_correo x where x.factura_id = f.id)
  order by (fc.cufe = f.cufe) desc nulls last, fc.llego_at desc
  limit 1;
$$;

create or replace function public.fac_buscar_foto(p_correo uuid)
returns uuid language sql stable security definer set search_path = public as $$
  select f.id from public.facturas_correo fc
  join public.facturas f on not exists (select 1 from public.facturas_correo x where x.factura_id = f.id) and (
       (f.cufe is not null and f.cufe = fc.cufe)
    or (f.location_id = fc.location_id and public.fac_num_norm(f.numero_factura) = public.fac_num_norm(fc.numero)
        and (f.monto is null or fc.total is null or abs(fc.total - f.monto) <= greatest(fc.total, f.monto) * 0.02))
    or (f.location_id = fc.location_id and f.monto is not null and fc.total is not null and abs(fc.total - f.monto) < 1
        and nullif(regexp_replace(coalesce(f.numero_factura, ''), '\D', '', 'g'), '') = regexp_replace(coalesce(fc.numero, ''), '\D', '', 'g')))
  where fc.id = p_correo and fc.factura_id is null
  order by (f.cufe = fc.cufe) desc nulls last, f.created_at desc
  limit 1;
$$;

create or replace function public.fac_correo_al_llegar()
returns trigger language plpgsql security definer set search_path = public as $$
declare v uuid;
begin
  v := public.fac_buscar_foto(new.id);
  if v is not null then perform public.fac_unir(new.id, v); end if;
  return null;
end;
$$;
drop trigger if exists fac_correo_al_llegar on public.facturas_correo;
create trigger fac_correo_al_llegar after insert on public.facturas_correo
  for each row execute function public.fac_correo_al_llegar();

create or replace function public.fac_foto_al_guardar()
returns trigger language plpgsql security definer set search_path = public as $$
declare v uuid;
begin
  if pg_trigger_depth() > 1 then return null; end if;   -- el update de fac_unir no vuelve a buscar
  v := public.fac_buscar_correo(new.id);
  if v is not null then perform public.fac_unir(v, new.id); end if;
  return null;
end;
$$;
drop trigger if exists fac_foto_al_guardar on public.facturas;
create trigger fac_foto_al_guardar after insert or update of cufe, numero_factura, monto on public.facturas
  for each row execute function public.fac_foto_al_guardar();

-- 5) Recibir sin foto (botón "Recibir"): queda en el área desde la que trabaja la persona.
create or replace function public.facturas_correo_recibir(p_correo uuid, p_area uuid)
returns void language plpgsql security definer set search_path = public as $$
declare c public.facturas_correo;
begin
  select * into c from public.facturas_correo where id = p_correo;
  if c.id is null then raise exception 'Factura no encontrada'; end if;
  if c.area_id is not null then raise exception 'Esta factura ya la recibió otra área'; end if;
  if not exists (select 1 from public.areas a where a.id = p_area and a.location_id = c.location_id) then
    raise exception 'Esa área no es de la sede de la factura'; end if;
  if not (public.has_area_access(p_area) or public.es_facturas() or public.is_super_admin()) then
    raise exception 'No tienes acceso a esa área'; end if;
  update public.facturas_correo set area_id = p_area, recibida_por = auth.uid(), recibida_en = now(),
    recibida_por_nombre = coalesce((select nullif(trim(name), '') from public.profiles where id = auth.uid()), 'Usuario')
  where id = p_correo;
  perform public.fac_aprender(c.location_id, c.nit_emisor, p_area);
end;
$$;

-- 6) Cambiar de área (la recibió el área equivocada): Facturas, super admin o admin de la sede. Mueve también la foto.
create or replace function public.facturas_correo_cambiar_area(p_correo uuid, p_area uuid)
returns void language plpgsql security definer set search_path = public as $$
declare c public.facturas_correo;
begin
  select * into c from public.facturas_correo where id = p_correo;
  if c.id is null then raise exception 'Factura no encontrada'; end if;
  if not (public.es_facturas() or public.is_super_admin() or (public.is_admin() and public.has_location_access(c.location_id))) then
    raise exception 'Solo Facturas o el admin de la sede cambian el área'; end if;
  if not exists (select 1 from public.areas a where a.id = p_area and a.location_id = c.location_id) then
    raise exception 'Esa área no es de la sede de la factura'; end if;
  update public.facturas_correo set area_id = p_area where id = p_correo;
  if c.factura_id is not null then update public.facturas set area_id = p_area where id = c.factura_id; end if;
  delete from public.facturas_proveedor_areas where location_id = c.location_id and nit = c.nit_emisor and area_id = c.area_id
    and not exists (select 1 from public.facturas_correo x where x.location_id = c.location_id and x.nit_emisor = c.nit_emisor
                    and x.area_id = c.area_id and x.id <> c.id);
  perform public.fac_aprender(c.location_id, c.nit_emisor, p_area);
end;
$$;

-- 7) Al tomar la foto: ¿ya llegó esta factura al correo? (por CUFE, o número de la sede, o mismos dígitos y total)
create or replace function public.facturas_correo_buscar(p_loc uuid, p_cufe text, p_numero text, p_total numeric)
returns setof public.facturas_correo language sql stable security definer set search_path = public as $$
  select fc.* from public.facturas_correo fc
  where fc.factura_id is null
    and (public.has_location_access(fc.location_id) or public.es_facturas() or public.is_super_admin())
    and ((nullif(p_cufe, '') is not null and fc.cufe = lower(p_cufe))
      or (fc.location_id = p_loc and public.fac_num_norm(fc.numero) = public.fac_num_norm(p_numero))
      or (fc.location_id = p_loc and p_total is not null and fc.total is not null and abs(fc.total - p_total) < 1
          and nullif(regexp_replace(coalesce(p_numero, ''), '\D', '', 'g'), '') = regexp_replace(coalesce(fc.numero, ''), '\D', '', 'g')))
  order by (fc.cufe = lower(p_cufe)) desc nulls last, fc.llego_at desc
  limit 1;
$$;
revoke execute on function public.facturas_correo_recibir(uuid, uuid) from public, anon;
revoke execute on function public.facturas_correo_cambiar_area(uuid, uuid) from public, anon;
revoke execute on function public.facturas_correo_buscar(uuid, text, text, numeric) from public, anon;
grant execute on function public.facturas_correo_recibir(uuid, uuid) to authenticated;
grant execute on function public.facturas_correo_cambiar_area(uuid, uuid) to authenticated;
grant execute on function public.facturas_correo_buscar(uuid, text, text, numeric) to authenticated;

notify pgrst, 'reload schema';

-- 8) Buzones de facturación: CAMBIA los correos y los puntos (slug) y corre esta parte. Devuelve la clave de cada
--    buzón para pegarla en su script de Google. Para ver los slugs: select slug, name from public.locations;
-- insert into public.facturas_buzones (correo, location_id)
-- select v.correo, l.id from (values
--   ('cantacorazoncontabilidad@gmail.com', 'canta-corazon')
-- ) v(correo, slug) join public.locations l on l.slug = v.slug
-- on conflict (correo) do update set location_id = excluded.location_id;
select b.correo, l.name as punto, b.token as clave_para_el_script from public.facturas_buzones b join public.locations l on l.id = b.location_id;
