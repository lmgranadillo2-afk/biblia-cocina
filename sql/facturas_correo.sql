-- Facturas por correo (decisión de Miguel, 14 dic 2026; como Kumo): un script de Google en cada Gmail de facturación
-- manda el XML y el PDF de cada factura electrónica a la función facturas-correo-recibir, que lee el XML oficial de la DIAN.
-- La factura del correo se une SOLA con la foto que sube la sede (por CUFE, o por número de factura en el mismo punto).
-- Solo desde el 14 dic 2026 (no se traen las viejas). No borra datos. Se puede correr más de una vez.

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
  recibida_at timestamptz not null default now()
);
create index if not exists facturas_correo_loc_idx on public.facturas_correo(location_id, fecha desc);
create index if not exists facturas_correo_num_idx on public.facturas_correo(location_id, numero);
alter table public.facturas_correo enable row level security;

-- Ver: Facturas, super admin, admin del punto, o quien ve la foto unida a esa factura.
drop policy if exists facturas_correo_ver on public.facturas_correo;
create policy facturas_correo_ver on public.facturas_correo for select to authenticated
  using (
    public.es_facturas() or public.is_super_admin()
    or (public.is_admin() and public.has_location_access(location_id))
    or (factura_id is not null and exists (select 1 from public.facturas f where f.id = facturas_correo.factura_id))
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

-- Une y pasa a la foto los datos oficiales del correo (proveedor, número, total y CUFE).
create or replace function public.fac_unir(p_correo uuid, p_factura uuid)
returns void language plpgsql security definer set search_path = public as $$
declare c public.facturas_correo;
begin
  update public.facturas_correo set factura_id = p_factura, unida_at = now()
  where id = p_correo and factura_id is null returning * into c;
  if c.id is null then return; end if;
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
  order by (fc.cufe = f.cufe) desc nulls last, fc.recibida_at desc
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

notify pgrst, 'reload schema';

-- 5) Buzones de facturación: CAMBIA los correos y los puntos (slug) y corre esta parte. Devuelve la clave de cada
--    buzón para pegarla en su script de Google. Para ver los slugs: select slug, name from public.locations;
-- insert into public.facturas_buzones (correo, location_id)
-- select v.correo, l.id from (values
--   ('cantacorazoncontabilidad@gmail.com', 'canta-corazon')
-- ) v(correo, slug) join public.locations l on l.slug = v.slug
-- on conflict (correo) do update set location_id = excluded.location_id;
select b.correo, l.name as punto, b.token as clave_para_el_script from public.facturas_buzones b join public.locations l on l.id = b.location_id;
