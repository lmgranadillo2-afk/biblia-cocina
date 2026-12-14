-- Facturas por correo (14 dic 2026): una factura del correo solo queda RECIBIDA cuando la sede le toma la foto
-- a la factura física (así se valida que el pedido llegó al punto). Se quita "Recibir sin foto" / "Asignar área".
-- La unión foto ↔ correo (fac_unir) y "Cambiar área" de una factura ya recibida siguen igual.
revoke execute on function public.facturas_correo_recibir(uuid, uuid) from authenticated;

-- Las que ya se habían recibido sin foto vuelven a "Por recibir".
update public.facturas_correo
set area_id = null, recibida_por = null, recibida_por_nombre = null, recibida_en = null
where factura_id is null and area_id is not null;
