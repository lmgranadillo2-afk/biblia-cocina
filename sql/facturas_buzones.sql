-- Buzones de facturación (Miguel, 14 dic 2026). Correr DESPUÉS de sql/facturas_correo.sql.
-- Devuelve la clave de cada buzón para pegarla en su script de Google. Se puede correr más de una vez.
insert into public.facturas_buzones (correo, location_id)
select v.correo, l.id from (values
  ('cantacorazoncontabilidad@cantinadossantos.com', 'canta-corazon-mtdsga9t'),
  ('contabilidad@cantinadossantos.com',             'dos-santos'),
  ('inversionesdscali@gmail.com',                   'dos-santos-cali-mtg0p7fs')
) v(correo, slug) join public.locations l on l.slug = v.slug
on conflict (correo) do update set location_id = excluded.location_id;

-- Deben salir los 3, cada uno con su punto y su clave.
select b.correo, l.name as punto, b.token as clave_para_el_script
from public.facturas_buzones b join public.locations l on l.id = b.location_id order by l.name;
