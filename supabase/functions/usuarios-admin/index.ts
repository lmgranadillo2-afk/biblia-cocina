// Supabase Edge Function "usuarios-admin": crear usuarios y cambiar contraseñas desde Admin → Usuarios.
//
// La usan el super admin (chef ejecutivo) y los directores operativos (rol admin) para la gente de SUS sedes.
// Las reglas de quién puede qué están en la base (sql/usuarios_cargos.sql): la función llama a usuario_guardar y
// usuarios_puede_gestionar con la sesión de quien la usa, así un director no puede salirse de su sede.
// Acciones:
//   { accion: "crear", cedula?, correo?, nombre, password, cargo, sedes: [], areas: [], extras: [] }
//     Si viene cédula, la cuenta entra con "<cédula>@biblia-cocina.vercel.app" (correo interno: la persona solo
//     escribe su cédula en la pantalla de entrada). Queda confirmada; no se manda ningún correo.
//   { accion: "password", user_id, password }
//   { accion: "desactivar" | "reactivar", user_id }  (reglas en usuario_desactivar, sql/usuarios_desactivar.sql)
//
// Despliegue: Supabase → Edge Functions → usuarios-admin → Code → pegar este código → Deploy.
// "Verify JWT" puede quedar ENCENDIDO. No necesita secretos nuevos.
import { createClient } from "npm:@supabase/supabase-js@2.45.4";

const DOMINIO_CEDULA = "biblia-cocina.vercel.app";
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const url = Deno.env.get("SUPABASE_URL")!;
    const admin = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
    const jwt = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
    const { data: quien } = await admin.auth.getUser(jwt);
    if (!quien?.user) return json({ error: "Inicia sesión en la app primero" }, 401);
    const { data: yo } = await admin.from("profiles").select("is_super_admin, role").eq("id", quien.user.id).maybeSingle();
    const esSuper = !!yo?.is_super_admin, esDirector = !esSuper && yo?.role === "admin";
    if (!esSuper && !esDirector) return json({ error: "Solo el chef ejecutivo y los directores pueden administrar usuarios" }, 403);
    // Cliente con la sesión de quien llama: las reglas de la base se aplican a su nombre.
    const comoYo = createClient(url, Deno.env.get("SUPABASE_ANON_KEY")!, { global: { headers: { Authorization: `Bearer ${jwt}` } } });

    const b = await req.json().catch(() => ({}));
    if (b.accion === "desactivar" || b.accion === "reactivar") {
      if (!b.user_id) return json({ error: "Falta la persona" }, 400);
      const activo = b.accion === "reactivar";
      // Primero las reglas en la base, a nombre de quien llama; luego se bloquea o desbloquea la cuenta.
      const { error: e0 } = await comoYo.rpc("usuario_desactivar", { p_user: String(b.user_id), p_activo: activo });
      if (e0) return json({ error: e0.message }, 403);
      const { error } = await admin.auth.admin.updateUserById(String(b.user_id), { ban_duration: activo ? "none" : "876000h" });
      if (error) return json({ error: "Quedó " + (activo ? "activo" : "sin accesos") + ", pero no se pudo " + (activo ? "desbloquear" : "bloquear") + " la cuenta: " + error.message }, 400);
      return json({ ok: true });
    }
    const password = String(b.password ?? "");
    if (password.length < 8) return json({ error: "La contraseña debe tener al menos 8 caracteres" }, 400);

    if (b.accion === "password") {
      if (!b.user_id) return json({ error: "Falta la persona" }, 400);
      if (!esSuper) {
        const { data: puede } = await comoYo.rpc("usuarios_puede_gestionar", { p_user: String(b.user_id) });
        if (puede !== true) return json({ error: "Esa persona no es de tu sede" }, 403);
      }
      const { error } = await admin.auth.admin.updateUserById(String(b.user_id), { password });
      if (error) return json({ error: "No se pudo cambiar: " + error.message }, 400);
      return json({ ok: true });
    }

    if (b.accion !== "crear") return json({ error: "Acción desconocida" }, 400);
    const cedula = String(b.cedula ?? "").replace(/\D/g, "");
    const correo = String(b.correo ?? "").trim().toLowerCase();
    const nombre = String(b.nombre ?? "").trim();
    const cargo = String(b.cargo ?? "");
    const sedes: string[] = Array.isArray(b.sedes) ? b.sedes.map(String) : [];
    const areas: string[] = Array.isArray(b.areas) ? b.areas.map(String) : [];
    const extras: string[] = Array.isArray(b.extras) ? b.extras.map(String) : [];
    if (!nombre) return json({ error: "Escribe el nombre" }, 400);
    if (!cedula && !correo) return json({ error: "Escribe la cédula o el correo" }, 400);
    if (cedula && !/^[0-9]{5,12}$/.test(cedula)) return json({ error: "La cédula debe tener de 5 a 12 números" }, 400);
    if (!cedula && !/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(correo)) return json({ error: "Ese correo no es válido" }, 400);
    if (esDirector) {
      // Antes de crear la cuenta: un director solo crea líderes y auxiliares con áreas de sus sedes.
      if (!["lider", "auxiliar"].includes(cargo)) return json({ error: "Un director solo puede crear líderes y auxiliares" }, 403);
      const { data: mias } = await comoYo.rpc("usuarios_mis_sedes");
      const misSedes = new Set((Array.isArray(mias) ? mias : []).map((x) => String(x)));
      const { data: ars } = areas.length ? await admin.from("areas").select("id, location_id").in("id", areas) : { data: [] };
      const lista = (ars ?? []) as { location_id: string }[];
      if (!areas.length || lista.length !== areas.length || lista.some((a) => !misSedes.has(String(a.location_id)))) {
        return json({ error: "Solo puedes dar áreas de tu sede" }, 403);
      }
    }
    const email = cedula ? `${cedula}@${DOMINIO_CEDULA}` : correo;

    const { data: creado, error: e1 } = await admin.auth.admin.createUser({ email, password, email_confirm: true, user_metadata: { name: nombre } });
    if (e1 || !creado?.user) {
      const msg = /already|registered|exists/i.test(e1?.message ?? "") ? `Ya existe una cuenta con esa ${cedula ? "cédula" : "dirección de correo"}` : "No se pudo crear: " + (e1?.message ?? "");
      return json({ error: msg }, 400);
    }
    const id = creado.user.id;
    // El disparador handle_new_user crea el perfil; aquí se completa nombre y correo.
    const { data: perfil } = await admin.from("profiles").select("id").eq("id", id).maybeSingle();
    if (perfil) await admin.from("profiles").update({ name: nombre, email, role: "cocina" }).eq("id", id);
    else await admin.from("profiles").insert({ id, name: nombre, email, role: "cocina" });
    // Cargo y accesos con las reglas de la base, a nombre de quien crea. Si no pasa, se deshace la cuenta.
    const { error: e2 } = await comoYo.rpc("usuario_guardar", { p_user: id, p_cargo: cargo, p_sedes: sedes, p_areas: areas, p_extras: extras });
    if (e2) {
      await admin.auth.admin.deleteUser(id);
      return json({ error: e2.message }, 400);
    }
    return json({ ok: true, id, acceso: cedula ? "cedula" : "correo" });
  } catch (e) {
    return json({ error: e instanceof Error ? e.message : String(e) }, 500);
  }
});
