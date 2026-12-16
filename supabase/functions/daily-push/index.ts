// Dipasang 16 Des 2026.
// Notifikasi pencapaian omset ke HP, tiap hari 17.00 WIB (cron daily-push → private.call_push).
// Isi tiap notifikasi dihitung di database (public.push_payloads): admin/manager = total CV SIP, sales = namanya sendiri.
// Kunci Web Push (VAPID) diisi sendiri oleh admin di Supabase > Edge Functions > Secrets:
//   VAPID_PUBLIC_KEY   kunci publik (juga ditaruh di index.html, boleh terlihat)
//   VAPID_PRIVATE_KEY  kunci rahasia (jangan ditulis di repo / chat)
// body {dry:true} = tidak mengirim, hanya mengembalikan isi notifikasi (untuk uji).
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";
import webpush from "npm:web-push@3.6.7";

const SECRET_KEY = (() => { try { return JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}").default; } catch (_) { return undefined; } })() ?? Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const db = createClient(Deno.env.get("SUPABASE_URL")!, SECRET_KEY);
const out = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { "Content-Type": "application/json" } });
const log = (ok: boolean, note: string) => db.from("sync_log").insert({ job: "daily-push", ok, note: note.slice(0, 300) });

Deno.serve(async (req) => {
  const key = req.headers.get("x-cron-key");
  if (!key) return out({ error: "Tidak diizinkan" }, 403);
  const { data: ok } = await db.rpc("check_cron_key", { k: key });
  if (ok !== true) return out({ error: "Tidak diizinkan" }, 403);
  // deno-lint-ignore no-explicit-any
  let body: any = {};
  try { body = await req.json(); } catch (_) { /* */ }
  try {
    const { data: rows, error } = await db.rpc("push_payloads");
    if (error) throw new Error(error.message);
    const list = rows ?? [];
    if (body.dry) return out({ ok: true, dry: true, n: list.length, items: list.map((r: { title: string; body: string }) => ({ title: r.title, body: r.body })) });

    const pub = Deno.env.get("VAPID_PUBLIC_KEY"), priv = Deno.env.get("VAPID_PRIVATE_KEY");
    if (!pub || !priv) { await log(false, "VAPID_PUBLIC_KEY / VAPID_PRIVATE_KEY belum diisi"); return out({ ok: false, error: "kunci VAPID belum diisi" }, 500); }
    webpush.setVapidDetails("https://rizkaproject.github.io/sales-sip/", pub, priv);

    let sent = 0, gone = 0, fail = 0;
    for (const r of list) {
      const payload = JSON.stringify({ title: r.title, body: r.body, url: "./?v=capai", tag: "pencapaian" });
      try {
        await webpush.sendNotification({ endpoint: r.endpoint, keys: { p256dh: r.p256dh, auth: r.auth } }, payload, { TTL: 6 * 3600, urgency: "normal" });
        sent++;
        await db.from("push_subs").update({ last_ok: new Date().toISOString() }).eq("id", r.id);
      } catch (e) {
        // deno-lint-ignore no-explicit-any
        const code = (e as any)?.statusCode;
        if (code === 404 || code === 410) { gone++; await db.from("push_subs").delete().eq("id", r.id); } // HP sudah mencabut izin / hapus aplikasi
        else fail++;
      }
    }
    await log(fail === 0, `terkirim ${sent}, dihapus ${gone}, gagal ${fail}`);
    return out({ ok: true, sent, gone, fail });
  } catch (e) {
    await log(false, String(e));
    return out({ ok: false, error: String(e) }, 500);
  }
});
