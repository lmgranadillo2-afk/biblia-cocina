// Supabase Edge Function "facturas-leer-ia": lee la foto de una factura con Claude (visión) y
// devuelve proveedor, número, monto y fecha para precargar el formulario de Facturas.
// No guarda nada; solo lee la imagen y responde el JSON extraído. El usuario siempre puede
// corregir o dejar vacío lo que la IA no haya podido leer.
//
// Entrada: { image_base64: string (sin el prefijo "data:..."), media_type: string }
// Salida:  { data: { proveedor, numero_factura, monto, fecha_factura, es_factura, legible, motivo, cufe, qr, productos } }
//          qr: dónde está el código QR de la DIAN en la foto ({x, y, w, h} en fracciones 0–1) para que la app lo lea
//          de cerca (14 dic 2026); null si no hay QR.
//          o { error: string }. es_factura/legible: la revisión de que la foto sí sea una factura completa y legible
//          (11 dic 2026); productos: renglones de la factura para elegir en las novedades (faltó / devolución).
//
// Despliegue: Supabase → Edge Functions → Deploy a new function → nombre "facturas-leer-ia" →
// pegar este código. "Verify JWT" debe quedar ENCENDIDO (requiere sesión de la app).
// Secreto nuevo requerido: ANTHROPIC_API_KEY (Supabase → Edge Functions → Secrets).

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

const MODELO = "claude-haiku-5-5";

const PROMPT = `Esta es una foto que alguien tomó como factura de compra de un restaurante en Colombia. Leé la imagen y
devolvé SOLO un JSON (sin texto adicional, sin markdown, sin explicación) con esta forma exacta:
{"es_factura": boolean, "legible": boolean, "motivo": string o null, "proveedor": string o null, "numero_factura": string o null,
 "monto": number o null, "fecha_factura": string o null, "cufe": string o null, "rotacion": 0 | 90 | 180 | 270,
 "qr": {"x": number, "y": number, "w": number, "h": number} o null,
 "productos": [{"descripcion": string, "cantidad": number o null, "unidad": string o null}]}

- es_factura: true si la foto es una factura de venta, factura electrónica o cuenta de cobro de un proveedor. false si es otra cosa
  (remisión sin valores, pedido, recibo de pago, foto de productos, pantalla, documento que no es factura, foto vacía).
- legible: true si se alcanzan a leer el proveedor, el total y los productos. false si está borrosa, cortada, muy oscura o incompleta.
- motivo: si es_factura o legible es false, una frase corta en español que diga por qué (ej. "La foto está borrosa", "Es una remisión, no una factura", "Falta la parte de abajo con el total"). Si todo está bien, null.
- proveedor: el nombre del negocio o proveedor que emite la factura.
- numero_factura: el número o consecutivo de la factura, tal como aparece.
- monto: el valor TOTAL a pagar, como número sin puntos, comas ni símbolo de moneda (ejemplo: 150000, nunca "$150.000").
- fecha_factura: la fecha de la factura en formato "YYYY-MM-DD". Si el año no se ve, asumí el año actual.
- cufe: si está impreso el CUFE (96 letras y números), copialo exacto; si no se ve completo, null.
- qr: la ubicación del código QR (el cuadro de puntos blanco y negro de la factura electrónica) EN LA IMAGEN TAL COMO LA RECIBES,
  sin girarla: x e y son la esquina superior izquierda y w y h el ancho y el alto, todo como fracción de 0 a 1 del ancho y alto de
  la imagen (ejemplo: {"x": 0.62, "y": 0.71, "w": 0.18, "h": 0.13}). Si no hay QR visible, null.
- rotacion: cuántos grados hay que girar la foto EN SENTIDO HORARIO para que el texto de la factura quede derecho (0 si ya está derecho; 90, 180 o 270 si está de lado o al revés).
- productos: cada renglón de producto de la factura (máximo 40), con su descripción tal como aparece, la cantidad y la unidad si se ven. Si no hay renglones legibles, [].
Si algún dato no se ve con claridad, devolvé null para ese campo en vez de adivinar. No inventes datos.`;

// Caja del QR en fracciones 0–1, con sentido; si no, null.
function cajaQr(q: unknown) {
  if (!q || typeof q !== "object") return null;
  const o = q as Record<string, unknown>;
  const n = (v: unknown) => (typeof v === "number" && isFinite(v) ? v : NaN);
  const x = n(o.x), y = n(o.y), w = n(o.w), h = n(o.h);
  if ([x, y, w, h].some(isNaN) || w <= 0.01 || h <= 0.01 || x < 0 || y < 0 || x + w > 1.05 || y + h > 1.05) return null;
  return { x, y, w: Math.min(w, 1 - x), h: Math.min(h, 1 - y) };
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const apiKey = Deno.env.get("ANTHROPIC_API_KEY");
    if (!apiKey) return json({ error: "Falta configurar ANTHROPIC_API_KEY en los secretos de Supabase" }, 500);

    const b = await req.json().catch(() => ({}));
    const imageBase64 = String(b.image_base64 ?? "");
    const mediaType = String(b.media_type ?? "image/jpeg");
    if (!imageBase64) return json({ error: "Falta la imagen" }, 400);
    if (!/^image\/(jpeg|png|webp|gif)$/.test(mediaType)) return json({ error: "Ese tipo de archivo no lo puede leer la IA" }, 400);

    const resp = await fetch("https://api.anthropic.com/v1/messages", {
      method: "POST",
      headers: {
        "content-type": "application/json",
        "x-api-key": apiKey,
        "anthropic-version": "2023-06-01",
      },
      body: JSON.stringify({
        model: MODELO,
        max_tokens: 2500,   // con los productos, 300 cortaba la respuesta y no se leía nada
        messages: [{
          role: "user",
          content: [
            { type: "image", source: { type: "base64", media_type: mediaType, data: imageBase64 } },
            { type: "text", text: PROMPT },
          ],
        }],
      }),
    });

    if (!resp.ok) {
      return json({ error: "La IA no pudo leer la factura (" + resp.status + ")" }, 502);
    }

    const result = await resp.json();
    const texto: string = result?.content?.[0]?.text ?? "{}";
    const m = texto.match(/\{[\s\S]*\}/);
    if (!m) return json({ error: "La IA no devolvió un resultado entendible" }, 502);

    let datos: Record<string, unknown>;
    try { datos = JSON.parse(m[0]); } catch { return json({ error: "La IA no devolvió un resultado entendible" }, 502); }

    return json({
      data: {
        proveedor: typeof datos.proveedor === "string" && datos.proveedor.trim() ? datos.proveedor.trim() : null,
        numero_factura: typeof datos.numero_factura === "string" && datos.numero_factura.trim() ? datos.numero_factura.trim() : null,
        monto: typeof datos.monto === "number" && isFinite(datos.monto) ? datos.monto : null,
        fecha_factura: typeof datos.fecha_factura === "string" && /^\d{4}-\d{2}-\d{2}$/.test(datos.fecha_factura) ? datos.fecha_factura : null,
        es_factura: typeof datos.es_factura === "boolean" ? datos.es_factura : null,
        legible: typeof datos.legible === "boolean" ? datos.legible : null,
        rotacion: [90, 180, 270].includes(Number(datos.rotacion)) ? Number(datos.rotacion) : 0,
        motivo: typeof datos.motivo === "string" && datos.motivo.trim() ? datos.motivo.trim().slice(0, 200) : null,
        qr: cajaQr(datos.qr),
        cufe: typeof datos.cufe === "string" && /^[0-9a-f]{96}$/i.test(datos.cufe.trim()) ? datos.cufe.trim().toLowerCase() : null,
        productos: Array.isArray(datos.productos)
          ? (datos.productos as Record<string, unknown>[]).slice(0, 40)
              .filter((x) => x && typeof x.descripcion === "string" && x.descripcion.trim())
              .map((x) => ({
                descripcion: String(x.descripcion).trim().slice(0, 120),
                cantidad: typeof x.cantidad === "number" && isFinite(x.cantidad) ? x.cantidad : null,
                unidad: typeof x.unidad === "string" && x.unidad.trim() ? x.unidad.trim().slice(0, 20) : null,
              }))
          : [],
      },
    });
  } catch (e) {
    return json({ error: e instanceof Error ? e.message : String(e) }, 500);
  }
});
