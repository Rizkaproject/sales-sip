// Dipasang 23 Des 2026. Pemberitahuan pesanan tertahan batas piutang (cron held-notify → private.call_held).
// Secrets (diisi sendiri oleh admin):
//   VAPID_PUBLIC_KEY, VAPID_PRIVATE_KEY  sama dengan daily-push
//   RESEND_API_KEY, DIGEST_FROM          sama dengan daily-email
//   HELD_TO  penerima email pesanan tertahan (admin, finance), pisahkan koma; kosong = pakai DIGEST_TO
// Juga: pesanan calon toko yang menunggu dibuat di Accurate → satu email ke penerima yang sama (HELD_TO).
// body {dry:true} = tidak mengirim dan tidak menandai, hanya mengembalikan jumlahnya.
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";
import webpush from "npm:web-push@3.6.7";

const SECRET_KEY = (() => { try { return JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}").default; } catch (_) { return undefined; } })() ?? Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const db = createClient(Deno.env.get("SUPABASE_URL")!, SECRET_KEY);
const out = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { "Content-Type": "application/json" } });
const log = (ok: boolean, note: string) => db.from("sync_log").insert({ job: "held-notify", ok, note: note.slice(0, 300) });
const WEB = "https://rizkaproject.github.io/sales-sip/";
const esc = (s: unknown) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]!));
const rp = (n: unknown) => "Rp " + Math.round(Number(n) || 0).toLocaleString("id-ID");

Deno.serve(async (req) => {
  const key = req.headers.get("x-cron-key");
  if (!key) return out({ error: "Tidak diizinkan" }, 403);
  const { data: ok } = await db.rpc("check_cron_key", { k: key });
  if (ok !== true) return out({ error: "Tidak diizinkan" }, 403);
  // deno-lint-ignore no-explicit-any
  let body: any = {};
  try { body = await req.json(); } catch (_) { /* */ }
  try {
    const { data, error } = await db.rpc("held_due");
    if (error) throw new Error(error.message);
    // deno-lint-ignore no-explicit-any
    const push: any[] = data?.push ?? [], mail: any[] = data?.mail ?? [];
    const w = await db.rpc("wait_due");
    if (w.error) throw new Error(w.error.message);
    // deno-lint-ignore no-explicit-any
    const wait: any[] = w.data ?? [];
    if (body.dry) return out({ ok: true, dry: true, push: push.map((p) => ({ order_id: p.order_id, hp: p.subs.length })), mail: mail.map((m) => m.order_id), wait: wait.map((m) => m.order_id) });

    const notes: string[] = [];
    const pushed: number[] = [], mailed: number[] = [], failed: number[] = [];

    const pub = Deno.env.get("VAPID_PUBLIC_KEY"), priv = Deno.env.get("VAPID_PRIVATE_KEY");
    if (push.length && pub && priv) {
      webpush.setVapidDetails(WEB, pub, priv);
      for (const p of push) {
        const payload = JSON.stringify({ title: "Pesanan tertahan: " + p.cust, body: "Belum dikirim ke Accurate. Ketuk untuk lihat alasannya.", url: "./?pesanan=" + p.order_id, tag: "tahan-" + p.order_id });
        for (const s of p.subs) {
          try {
            await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, payload, { TTL: 290, urgency: "high" });
          } catch (e) {
            // deno-lint-ignore no-explicit-any
            const code = (e as any)?.statusCode;
            if (code === 404 || code === 410) await db.from("push_subs").delete().eq("id", s.id);
            else notes.push(`push #${p.order_id} gagal ${code ?? ""}`);
          }
        }
        pushed.push(p.order_id);
      }
    } else if (push.length) notes.push("kunci VAPID belum diisi");

    const apiKey = Deno.env.get("RESEND_API_KEY");
    const to = (Deno.env.get("HELD_TO") || Deno.env.get("DIGEST_TO") || "").split(",").map((s) => s.trim()).filter(Boolean);
    if (mail.length && apiKey && to.length) {
      for (const m of mail) {
        const html = `<div style="font-family:Arial,sans-serif;color:#14213d;font-size:15px;line-height:1.6"><p>Halo,</p><p>Ada pesanan yang <b>ditahan</b> karena batas piutang dan belum dikirim ke Accurate:</p><ul><li>Toko: <b>${esc(m.cust)}</b></li><li>Sales: ${esc(m.sales)}</li><li>Total: <b>${esc(rp(m.total))}</b></li><li>Alasan: ${esc(m.reason)}</li><li>Pesanan web no. ${esc(m.order_id)}</li></ul><p><a href="${WEB}?pesanan=${encodeURIComponent(m.order_id)}">Buka pesanan di dashboard</a></p></div>`;
        let sent = 0;
        // satu per satu: kalau satu alamat ditolak, yang lain tetap terkirim
        for (const addr of to) {
          const r = await fetch("https://api.resend.com/emails", {
            method: "POST", headers: { "Authorization": `Bearer ${apiKey}`, "Content-Type": "application/json" },
            body: JSON.stringify({ from: Deno.env.get("DIGEST_FROM") || "Dashboard SIP <onboarding@resend.dev>", to: [addr], subject: `Pesanan tertahan: ${m.cust} · ${rp(m.total)}`, html }),
          });
          if (r.ok) sent++; else notes.push(`email #${m.order_id} ditolak ${r.status}`);
        }
        (sent ? mailed : failed).push(m.order_id);
      }
    } else if (mail.length) { notes.push("RESEND_API_KEY / HELD_TO belum diisi"); failed.push(...mail.map((m) => m.order_id)); }

    const waitOk: number[] = [], waitFail: number[] = [];

    if (wait.length && apiKey && to.length) {
      for (const m of wait) {
        const html = `<div style="font-family:Arial,sans-serif;color:#14213d;font-size:15px;line-height:1.6"><p>Halo,</p><p>Ada pesanan dari <b>calon toko</b> yang belum bisa dikirim ke Accurate, karena tokonya belum jadi pelanggan:</p><ul><li>Toko: <b>${esc(m.cust)}</b></li><li>Alamat: ${esc(m.address || "-")}</li><li>Sales: ${esc(m.sales)}</li><li>Total: <b>${esc(rp(m.total))}</b></li><li>Pesanan web no. ${esc(m.order_id)}</li></ul><p><b>Langkahnya:</b></p><ol><li>Buat pelanggan di Accurate, salesman default: ${esc(m.salesman || "-")}.</li><li>Tunggu web menarik data pelanggan (paling lama sekitar 3 jam).</li><li>Di web: Kunjungan → Calon toko → <b>Hubungkan</b>. Pesanan terkirim otomatis.</li></ol><p>Pesanan tidak perlu diinput ulang.</p><p><a href="${WEB}?pesanan=${encodeURIComponent(m.order_id)}">Buka pesanan di dashboard</a></p></div>`;
        let sent = 0;
        for (const addr of to) {
          const r = await fetch("https://api.resend.com/emails", {
            method: "POST", headers: { "Authorization": `Bearer ${apiKey}`, "Content-Type": "application/json" },
            body: JSON.stringify({ from: Deno.env.get("DIGEST_FROM") || "Dashboard SIP <onboarding@resend.dev>", to: [addr], subject: `Buat pelanggan di Accurate: ${m.cust} · ${rp(m.total)}`, html }),
          });
          if (r.ok) sent++; else notes.push(`email calon #${m.order_id} ditolak ${r.status}`);
        }
        (sent ? waitOk : waitFail).push(m.order_id);
      }
    } else if (wait.length) { notes.push("RESEND_API_KEY / HELD_TO belum diisi"); waitFail.push(...wait.map((m) => m.order_id)); }
    if (wait.length) {
      const { error: e3 } = await db.rpc("wait_mark", { p_mailed: waitOk, p_failed: waitFail });
      if (e3) throw new Error(e3.message);
    }

    const { error: e2 } = await db.rpc("held_mark", { p_pushed: pushed, p_mailed: mailed, p_mail_failed: failed });
    if (e2) throw new Error(e2.message);
    await log(!notes.length, `notif ${pushed.length}, email ${mailed.length}, calon ${waitOk.length}${notes.length ? " · " + notes.join("; ") : ""}`);
    return out({ ok: true, pushed: pushed.length, mailed: mailed.length, failed: failed.length });
  } catch (e) {
    await log(false, String(e));
    return out({ ok: false, error: String(e) }, 500);
  }
});
