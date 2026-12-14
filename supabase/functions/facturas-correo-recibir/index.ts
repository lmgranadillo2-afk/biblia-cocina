// Supabase Edge Function "facturas-correo-recibir" (14 dic 2026): recibe del script de Google de cada Gmail de
// facturación el XML y el PDF de una factura electrónica, lee el XML oficial de la DIAN (UBL 2.1, normalmente dentro
// de un AttachedDocument) y guarda la factura en facturas_correo. La base la une sola con la foto de la sede.
//
// Entrada (POST, JSON), header "x-buzon-token": la clave del buzón (tabla facturas_buzones):
//   { gmail_id, de, asunto, archivos: [{ nombre, base64 }] }   (el script ya descomprimió el .zip)
// Salida: { ok: true, cufe, numero, proveedor } | { ok: true, ignorado: "motivo" } | { error }
//
// Despliegue: Supabase → Edge Functions → Deploy a new function → nombre "facturas-correo-recibir" → pegar este código.
// "Verify JWT" debe quedar APAGADO (el script de Google no tiene sesión; la seguridad es la clave del buzón).

import { createClient } from "npm:@supabase/supabase-js@2.45.4";
import { XMLParser } from "npm:fast-xml-parser@4.4.1";

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

const parser = new XMLParser({
  ignoreAttributes: false, attributeNamePrefix: "@_", removeNSPrefix: true,
  parseTagValue: false, parseAttributeValue: false, trimValues: true,
});

// deno-lint-ignore no-explicit-any
type N = any;
const lista = (v: N): N[] => (v == null ? [] : Array.isArray(v) ? v : [v]);
const txt = (v: N): string => {
  if (v == null) return "";
  if (Array.isArray(v)) return txt(v[0]);
  if (typeof v === "object") return String(v["#text"] ?? "").trim();
  return String(v).trim();
};
const num = (v: N): number | null => { const n = parseFloat(txt(v)); return isFinite(n) ? n : null; };

function bytesDe(b64: string): Uint8Array {
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}
function textoXml(bytes: Uint8Array): string {
  const cabeza = new TextDecoder("ascii").decode(bytes.slice(0, 200));
  const enc = (cabeza.match(/encoding=["']([\w-]+)["']/i)?.[1] ?? "utf-8").toLowerCase();
  try { return new TextDecoder(enc).decode(bytes); } catch { return new TextDecoder("utf-8").decode(bytes); }
}

// Devuelve el documento (Invoice / CreditNote / DebitNote) y su tipo, buscando dentro del AttachedDocument si hace falta.
function documentoDian(xml: string): { doc: N; tipo: string } | null {
  let raiz: N;
  try { raiz = parser.parse(xml); } catch { return null; }
  for (const [clave, tipo] of [["Invoice", "factura"], ["CreditNote", "nota_credito"], ["DebitNote", "nota_debito"]]) {
    if (raiz[clave]) return { doc: raiz[clave], tipo };
  }
  const ad = raiz.AttachedDocument;
  if (!ad) return null;
  for (const att of lista(ad.Attachment)) {
    const desc = txt(att?.ExternalReference?.Description);
    if (desc && desc.includes("<")) { const r = documentoDian(desc); if (r) return r; }
  }
  return null;
}

function leer(doc: N, tipo: string) {
  const prov = doc.AccountingSupplierParty?.Party ?? {};
  const pts = lista(prov.PartyTaxScheme)[0] ?? {};
  const legal = lista(prov.PartyLegalEntity)[0] ?? {};
  const totales = doc.LegalMonetaryTotal ?? doc.RequestedMonetaryTotal ?? {};
  const iva = lista(doc.TaxTotal).reduce((s: number, t: N) => s + (num(t?.TaxAmount) ?? 0), 0);
  const lineas = lista(doc.InvoiceLine ?? doc.CreditNoteLine ?? doc.DebitNoteLine);
  const productos = lineas.slice(0, 200).map((l: N) => {
    const cant = l.InvoicedQuantity ?? l.CreditedQuantity ?? l.DebitedQuantity;
    return {
      descripcion: lista(l.Item?.Description).map(txt).filter(Boolean).join(" ").slice(0, 200) || txt(l.Item?.SellersItemIdentification?.ID),
      cantidad: num(cant),
      unidad: typeof cant === "object" && !Array.isArray(cant) ? (cant["@_unitCode"] ?? null) : null,
      precio: num(l.Price?.PriceAmount),
      total: num(l.LineExtensionAmount),
    };
  });
  const cli = doc.AccountingCustomerParty?.Party ?? {};
  return {
    tipo,
    nit_cliente: txt(lista(cli.PartyTaxScheme)[0]?.CompanyID) || txt(lista(cli.PartyLegalEntity)[0]?.CompanyID) || null,
    cufe: txt(doc.UUID).toLowerCase(),
    numero: txt(doc.ID) || null,
    fecha: /^\d{4}-\d{2}-\d{2}$/.test(txt(doc.IssueDate)) ? txt(doc.IssueDate) : null,
    nit_emisor: txt(pts.CompanyID) || txt(legal.CompanyID) || null,
    proveedor: txt(pts.RegistrationName) || txt(legal.RegistrationName) || txt(lista(prov.PartyName)[0]?.Name) || null,
    subtotal: num(totales.LineExtensionAmount),
    iva: Math.round(iva * 100) / 100,
    total: num(totales.PayableAmount),
    productos,
  };
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "Solo POST" }, 405);
  try {
    const token = req.headers.get("x-buzon-token") ?? "";
    if (!/^[0-9a-f-]{36}$/i.test(token)) return json({ error: "Falta la clave del buzón" }, 401);
    const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
    const { data: buzon } = await admin.from("facturas_buzones").select("correo, location_id, activo").eq("token", token).maybeSingle();
    if (!buzon || !buzon.activo) return json({ error: "Clave de buzón no válida" }, 401);

    const b = await req.json().catch(() => ({}));
    const archivos: { nombre: string; base64: string }[] = Array.isArray(b.archivos) ? b.archivos : [];
    let datos: ReturnType<typeof leer> | null = null, xmlBytes: Uint8Array | null = null, pdfBytes: Uint8Array | null = null;
    for (const a of archivos) {
      const nombre = String(a?.nombre ?? "").toLowerCase();
      if (!a?.base64) continue;
      if (nombre.endsWith(".xml") && !datos) {
        const bytes = bytesDe(a.base64);
        const r = documentoDian(textoXml(bytes));
        if (r) { const d = leer(r.doc, r.tipo); if (/^[0-9a-f]{64,128}$/.test(d.cufe)) { datos = d; xmlBytes = bytes; } }
      } else if (nombre.endsWith(".pdf") && !pdfBytes) {
        pdfBytes = bytesDe(a.base64);
      }
    }
    if (!datos) return json({ ok: true, ignorado: "El correo no trae XML de factura electrónica" });

    // Solo facturas de PROVEEDORES: el sistema de caja de las sedes manda copia de sus propias ventas a estos correos.
    const digitos = (t: string | null) => String(t ?? "").replace(/\D/g, "");
    const { data: sedes } = await admin.from("locations").select("nit");
    const nitPropio = (sedes ?? []).map((x: { nit: string | null }) => digitos(x.nit)).filter((n: string) => n.length >= 6);
    const emisor = digitos(datos.nit_emisor);
    const esNuestro = (n: string) => !!n && nitPropio.some((m: string) => m === n || (m.startsWith(n) && m.length - n.length === 1));
    if (esNuestro(emisor)) return json({ ok: true, ignorado: "Es una venta de la propia sede, no una factura de proveedor" });
    if (digitos(datos.nit_cliente) === "222222222222") return json({ ok: true, ignorado: "Es una venta a consumidor final" });
    const { nit_cliente: _nc, ...guardar } = datos;

    const { data: ya } = await admin.from("facturas_correo").select("id").eq("cufe", datos.cufe).maybeSingle();
    if (ya) return json({ ok: true, ignorado: "Ya estaba registrada", cufe: datos.cufe });

    const carpeta = `${buzon.location_id}/${(datos.fecha ?? new Date().toISOString()).slice(0, 7)}`;
    const subir = async (bytes: Uint8Array | null, ext: string, tipo: string) => {
      if (!bytes) return null;
      const path = `${carpeta}/${datos!.cufe}.${ext}`;
      const { error } = await admin.storage.from("facturas-correo").upload(path, bytes, { contentType: tipo, upsert: true });
      return error ? null : path;
    };
    const xml_path = await subir(xmlBytes, "xml", "application/xml");
    const pdf_path = await subir(pdfBytes, "pdf", "application/pdf");

    const { error } = await admin.from("facturas_correo").insert({
      ...guardar, location_id: buzon.location_id, correo: buzon.correo, gmail_id: String(b.gmail_id ?? "") || null, xml_path, pdf_path,
    });
    if (error && !/duplicate key/i.test(error.message)) return json({ error: error.message }, 500);
    await admin.from("facturas_buzones").update({ ultimo_envio: new Date().toISOString() }).eq("token", token);
    return json({ ok: true, cufe: datos.cufe, numero: datos.numero, proveedor: datos.proveedor });
  } catch (e) {
    return json({ error: e instanceof Error ? e.message : String(e) }, 500);
  }
});
