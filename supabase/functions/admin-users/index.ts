// Admin: undang pengguna (link undangan), kirim ulang link, ubah role, hapus. Hanya untuk role admin.
// Link dibuat tanpa kirim email, jadi admin bisa membagikannya lewat WhatsApp.
// Kode di link baru dipakai saat penerima menekan tombol, jadi tidak "terpakai" oleh pratinjau link.
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";
const SECRET_KEY = (() => { try { return JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}").default; } catch (_) { return undefined; } })() ?? Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const out = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...cors, "Content-Type": "application/json" } });
const ROLES = ["admin", "manager", "supervisor", "sales"];
// Daftar nama salesman: terima array atau teks dipisah ';' → nama unik tanpa spasi tepi
const names = (s: unknown) =>
  [...new Set((Array.isArray(s) ? s : String(s ?? "").split(";")).map((x) => String(x ?? "").trim()).filter(Boolean))];

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  const admin = createClient(Deno.env.get("SUPABASE_URL")!, SECRET_KEY);
  const jwt = (req.headers.get("Authorization") ?? "").replace("Bearer ", "");
  const { data: u } = await admin.auth.getUser(jwt);
  if (!u?.user) return out({ error: "Belum login" }, 401);
  const { data: me } = await admin.from("profiles").select("role,nama").eq("id", u.user.id).single();
  if (me?.role !== "admin") return out({ error: "Hanya admin" }, 403);

  // deno-lint-ignore no-explicit-any
  let body: any = {};
  try { body = await req.json(); } catch (_) { return out({ error: "Data tidak valid" }, 400); }
  const log = (action: string) => admin.from("change_log").insert({ by_user: u.user.id, by_name: me.nama, action });
  const redirectTo = typeof body.redirectTo === "string" && /^https:\/\//.test(body.redirectTo) ? body.redirectTo : undefined;
  // Link aman dari "pratinjau link" WhatsApp: kode baru dipakai setelah orangnya menekan tombol di web
  // deno-lint-ignore no-explicit-any
  const safeLink = (props: any, type: string) =>
    redirectTo && props?.hashed_token ? `${redirectTo}?t=${encodeURIComponent(props.hashed_token)}&k=${type}` : props.action_link;
  // sales & supervisor: satu atau beberapa nama salesman Accurate dipisah ';' (dibaca my_salesmen() di database); lainnya: semua
  const clean = (role: string, s: unknown) =>
    role === "sales" || role === "supervisor" ? names(s).join(";") || null : null;

  if (body.action === "invite") {
    const email = String(body.email ?? "").trim().toLowerCase();
    const role = ROLES.includes(body.role) ? body.role : "sales";
    const nama = String(body.nama ?? "").trim();
    const salesman = clean(role, body.salesman);
    if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) return out({ error: "Email tidak valid" }, 400);
    if (role === "sales" && !salesman) return out({ error: "Centang minimal satu nama salesman" }, 400);
    if (role === "supervisor" && !salesman) return out({ error: "Centang minimal satu sales" }, 400);
    const { data, error } = await admin.auth.admin.generateLink({ type: "invite", email, options: { data: { nama }, redirectTo } });
    if (error) return out({ error: error.message }, 400);
    await admin.from("profiles").update({ nama, role, salesman }).eq("id", data.user.id);
    await log(`mengundang ${nama || email} sebagai ${role}`);
    return out({ ok: true, link: safeLink(data.properties, "invite") });
  }
  if (body.action === "link") {
    const { data: p } = await admin.from("profiles").select("email,status").eq("id", body.id).single();
    if (!p) return out({ error: "Pengguna tidak ditemukan" }, 404);
    const type = p.status === "Aktif" ? "recovery" : "invite";
    // deno-lint-ignore no-explicit-any
    const { data, error } = await admin.auth.admin.generateLink({ type, email: p.email, options: { redirectTo } } as any);
    if (error) return out({ error: error.message }, 400);
    return out({ ok: true, link: safeLink(data.properties, type) });
  }
  if (body.action === "update") {
    const role = ROLES.includes(body.role) ? body.role : null;
    if (!role) return out({ error: "Role tidak valid" }, 400);
    if (body.id === u.user.id && role !== "admin") return out({ error: "Tidak bisa menurunkan role sendiri" }, 400);
    const { error } = await admin.from("profiles").update({ role, salesman: clean(role, body.salesman) }).eq("id", body.id);
    if (error) return out({ error: error.message }, 400);
    await log(`mengubah role pengguna jadi ${role}`);
    return out({ ok: true });
  }
  if (body.action === "delete") {
    if (body.id === u.user.id) return out({ error: "Tidak bisa menghapus diri sendiri" }, 400);
    const { error } = await admin.auth.admin.deleteUser(body.id);
    if (error) return out({ error: error.message }, 400);
    await log("menghapus satu pengguna");
    return out({ ok: true });
  }
  return out({ error: "Aksi tidak dikenal" }, 400);
});
