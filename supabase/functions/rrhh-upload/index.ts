// Enlace del candidato (vinculacion.html?token=...): sin sesión, todo pasa por aquí con la service role.
// Verify JWT APAGADO (el candidato no tiene usuario). El token es la única llave: 48 caracteres al azar.
//   GET  ?token=...                         → su solicitud, documentos y referencias
//   POST { token, accion, ... }             → perfil | documento | eliminar_documento | referencia | eliminar_referencia | completar
import { createClient } from "npm:@supabase/supabase-js@2";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
};
const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...CORS, "Content-Type": "application/json" } });
const TIPOS = new Set(["hoja_vida", "cedula", "cert_eps", "cert_pension", "cert_estudios", "cert_manipulacion", "cert_judicial", "cert_bancario",
  "cert_laboral", "registro_civil_matrimonio", "declaracion_extrajuicio", "doc_identidad_conyuge", "cert_laboral_conyuge", "registro_civil_hijo",
  "tarjeta_identidad_hijo", "cert_escolaridad_hijo", "registro_civil_trabajador", "cedula_padre", "cert_supervivencia"]);
const MAX = 8 * 1024 * 1024;

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
  try {
    const body = req.method === "POST" ? await req.json().catch(() => ({})) : {};
    const token = String(req.method === "GET" ? new URL(req.url).searchParams.get("token") ?? "" : body.token ?? "");
    if (!/^[a-f0-9]{32,64}$/.test(token)) return json({ error: "Este enlace no es válido. Pídele a Recursos humanos que te lo vuelva a mandar." }, 404);
    const { data: s } = await db.from("rrhh_solicitudes").select("*, locations(name)").eq("token", token).maybeSingle();
    if (!s || s.estado === "descartado") return json({ error: "Este enlace no es válido. Pídele a Recursos humanos que te lo vuelva a mandar." }, 404);
    const vencido = s.estado === "pendiente" && new Date(s.expira_at) < new Date();
    const historial = (texto: string) => db.from("rrhh_historial").insert({ solicitud_id: s.id, texto, por: s.nombre_candidato });

    if (req.method === "GET") {
      const [docs, refs] = await Promise.all([
        db.from("rrhh_documentos").select("id, tipo, nombre_archivo, estado, motivo, subido_at").eq("solicitud_id", s.id).order("subido_at"),
        db.from("rrhh_referencias").select("id, nombre, telefono, relacion").eq("solicitud_id", s.id).order("created_at"),
      ]);
      return json({
        nombre_candidato: s.nombre_candidato, cargo: s.cargo, punto: s.locations?.name ?? null, expira_at: s.expira_at, estado: s.estado,
        estado_civil: s.estado_civil, tiene_hijos: s.tiene_hijos, conyuge_trabaja: s.conyuge_trabaja, tiene_padres_dependientes: s.tiene_padres_dependientes,
        documentos: docs.data ?? [], referencias: refs.data ?? [], bloqueado: s.estado === "revisado", vencido,
      });
    }
    if (req.method !== "POST") return json({ error: "Método no permitido" }, 405);
    if (s.estado === "revisado") return json({ error: "Recursos humanos ya aprobó tu documentación." }, 400);
    if (vencido) return json({ error: "Tu enlace venció. Pídele a Recursos humanos que te dé más días." }, 400);

    const a = body.accion;
    if (a === "perfil") {
      const civil = ["soltero", "casado", "union_libre"].includes(body.estado_civil) ? body.estado_civil : null;
      const { error } = await db.from("rrhh_solicitudes").update({ estado_civil: civil, tiene_hijos: !!body.tiene_hijos,
        conyuge_trabaja: !!body.conyuge_trabaja, tiene_padres_dependientes: !!body.tiene_padres_dependientes }).eq("id", s.id);
      return error ? json({ error: error.message }, 400) : json({ ok: true });
    }
    if (a === "documento") {
      const tipo = String(body.tipo ?? "");
      if (!TIPOS.has(tipo)) return json({ error: "Tipo de documento no válido" }, 400);
      const ct = String(body.content_type ?? "");
      if (!/^(image\/(jpeg|png|webp|heic|heif)|application\/pdf)$/.test(ct)) return json({ error: "Sube una foto o un PDF" }, 400);
      const bytes = Uint8Array.from(atob(String(body.contenido_base64 ?? "")), (c) => c.charCodeAt(0));
      if (!bytes.length) return json({ error: "El archivo llegó vacío" }, 400);
      if (bytes.length > MAX) return json({ error: "El archivo pesa más de 8 MB. Toma la foto otra vez." }, 400);
      const ext = ct === "application/pdf" ? "pdf" : ct.split("/")[1].replace("jpeg", "jpg");
      const path = `${s.id}/${tipo}/${crypto.randomUUID()}.${ext}`;
      const up = await db.storage.from("rrhh-documentos").upload(path, bytes, { contentType: ct });
      if (up.error) return json({ error: "No se pudo guardar el archivo: " + up.error.message }, 400);
      // Si RRHH pidió corregir este documento, el archivo nuevo reemplaza al rechazado.
      const { data: viejos } = await db.from("rrhh_documentos").select("id, storage_path").eq("solicitud_id", s.id).eq("tipo", tipo).eq("estado", "corregir");
      if (viejos?.length) {
        await db.storage.from("rrhh-documentos").remove(viejos.map((v) => v.storage_path));
        await db.from("rrhh_documentos").delete().in("id", viejos.map((v) => v.id));
      }
      const { error } = await db.from("rrhh_documentos").insert({ solicitud_id: s.id, tipo, storage_path: path,
        nombre_archivo: String(body.nombre_archivo ?? "archivo").slice(0, 120), estado: "subido" });
      if (error) return json({ error: error.message }, 400);
      await historial(viejos?.length ? "Volvió a subir un documento que había que corregir" : "Subió un documento");
      return json({ ok: true });
    }
    if (a === "eliminar_documento") {
      const { data: d } = await db.from("rrhh_documentos").select("id, storage_path, estado").eq("id", String(body.documento_id ?? "")).eq("solicitud_id", s.id).maybeSingle();
      if (!d) return json({ error: "Documento no encontrado" }, 404);
      if (d.estado === "aprobado") return json({ error: "Ese documento ya fue aprobado" }, 400);
      await db.storage.from("rrhh-documentos").remove([d.storage_path]);
      await db.from("rrhh_documentos").delete().eq("id", d.id);
      return json({ ok: true });
    }
    if (a === "referencia") {
      const nombre = String(body.nombre ?? "").trim().slice(0, 80), telefono = String(body.telefono ?? "").trim().slice(0, 30);
      if (!nombre || !telefono) return json({ error: "Escribe el nombre y el celular" }, 400);
      const { count } = await db.from("rrhh_referencias").select("id", { count: "exact", head: true }).eq("solicitud_id", s.id);
      if ((count ?? 0) >= 2) return json({ error: "Ya tienes 2 referencias" }, 400);
      const { error } = await db.from("rrhh_referencias").insert({ solicitud_id: s.id, nombre, telefono, relacion: String(body.relacion ?? "").trim().slice(0, 80) || null });
      return error ? json({ error: error.message }, 400) : json({ ok: true });
    }
    if (a === "eliminar_referencia") {
      await db.from("rrhh_referencias").delete().eq("id", String(body.referencia_id ?? "")).eq("solicitud_id", s.id);
      return json({ ok: true });
    }
    if (a === "completar") {
      const { error } = await db.from("rrhh_solicitudes").update({ estado: "completo", completado_at: new Date().toISOString() }).eq("id", s.id);
      if (error) return json({ error: error.message }, 400);
      await historial("Envió sus documentos a revisión");
      return json({ ok: true });
    }
    return json({ error: "Acción no válida" }, 400);
  } catch (e) {
    return json({ error: "Error: " + ((e as Error).message ?? e) }, 500);
  }
});
