// Ringkasan harian masukan pengguna lewat email. Hanya dipanggil terjadwal (x-cron-key), tiap pagi 07.00 WIB.
// Isi: masukan yang masuk 24 jam terakhir + jumlah yang masih menunggu keputusan. Tidak ada masukan baru = tidak kirim.
// Pengirim email: Resend (https://resend.com). Rahasia diisi sendiri oleh admin di Supabase > Edge Functions > Secrets:
//   RESEND_API_KEY  kunci API Resend
//   DIGEST_TO       alamat email penerima (boleh beberapa, pisahkan dengan koma)
//   DIGEST_FROM     opsional, default "Dashboard SIP <onboarding@resend.dev>"
// body {dry:true} = tidak mengirim, hanya mengembalikan isi email (untuk uji).
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";
const SECRET_KEY = (() => { try { return JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}").default; } catch (_) { return undefined; } })() ?? Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const db = createClient(Deno.env.get("SUPABASE_URL")!, SECRET_KEY);
const out = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { "Content-Type": "application/json" } });
const WEB = "https://rizkaproject.github.io/sales-sip/";
const KIND: Record<string, string> = { ide: "Ide baru", salah: "Ada yang salah", angka: "Angka aneh", lain: "Lainnya" };

const esc = (s: unknown) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]!));
// waktu WIB "14 Des 07.30"
function wib(iso: string) {
  const d = new Date(new Date(iso).getTime() + 7 * 3600e3);
  const bln = ["Jan", "Feb", "Mar", "Apr", "Mei", "Jun", "Jul", "Agu", "Sep", "Okt", "Nov", "Des"][d.getUTCMonth()];
  return `${d.getUTCDate()} ${bln} ${String(d.getUTCHours()).padStart(2, "0")}.${String(d.getUTCMinutes()).padStart(2, "0")}`;
}

async function build() {
  const since = new Date(Date.now() - 24 * 3600e3).toISOString();
  const { data: rows, error } = await db.from("feedback").select("id,created_at,user_name,user_role,kind,page,body,status")
    .gte("created_at", since).order("created_at");
  if (error) throw new Error(error.message);
  const { count: pending } = await db.from("feedback").select("id", { count: "exact", head: true }).eq("status", "baru");
  const list = rows ?? [];
  const items = list.map((r) => `
<tr><td style="padding:12px 0;border-bottom:1px solid #e3e8f0">
<div style="font-size:13px;color:#667085">#${r.id} · ${esc(wib(r.created_at))} · ${esc(r.user_name)} (${esc(r.user_role)}) · <b>${esc(KIND[r.kind] ?? r.kind)}</b>${r.page ? " · menu " + esc(r.page) : ""}</div>
<div style="font-size:15px;color:#14213d;margin-top:4px;white-space:pre-wrap">${esc(r.body)}</div>
</td></tr>`).join("");
  const subject = `Masukan dashboard: ${list.length} baru, ${pending ?? 0} menunggu keputusan`;
  const html = `<div style="font-family:Arial,sans-serif;max-width:640px">
<p style="font-size:15px;color:#14213d">Halo,</p>
<p style="font-size:15px;color:#14213d">Ada <b>${list.length} masukan baru</b> di Dashboard SIP dalam 24 jam terakhir.
Total yang <b>masih menunggu keputusan: ${pending ?? 0}</b>.</p>
<table style="width:100%;border-collapse:collapse">${items}</table>
<p style="font-size:15px;margin-top:20px"><a href="${WEB}" style="color:#1f5fd1">Buka dashboard</a>, lalu klik tombol <b>Masukan</b> &gt; <b>Semua masukan</b> untuk menyetujui atau menolak.</p>
<p style="font-size:12px;color:#667085">Email otomatis dari Dashboard SIP, dikirim tiap pagi hanya kalau ada masukan baru.</p>
</div>`;
  return { n: list.length, pending: pending ?? 0, subject, html };
}

Deno.serve(async (req) => {
  const key = req.headers.get("x-cron-key");
  if (!key) return out({ error: "Tidak diizinkan" }, 403);
  const { data: ok } = await db.rpc("check_cron_key", { k: key });
  if (ok !== true) return out({ error: "Tidak diizinkan" }, 403);
  // deno-lint-ignore no-explicit-any
  let body: any = {};
  try { body = await req.json(); } catch (_) { /* */ }
  try {
    const m = await build();
    if (body.dry) return out({ ok: true, dry: true, ...m });
    if (!m.n) return out({ ok: true, sent: false, note: "tidak ada masukan baru" });
    const apiKey = Deno.env.get("RESEND_API_KEY");
    const to = (Deno.env.get("DIGEST_TO") ?? "").split(",").map((s) => s.trim()).filter(Boolean);
    if (!apiKey || !to.length) {
      await db.from("sync_log").insert({ job: "feedback-digest", ok: false, note: "RESEND_API_KEY / DIGEST_TO belum diisi" });
      return out({ ok: false, error: "RESEND_API_KEY / DIGEST_TO belum diisi" }, 500);
    }
    const r = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: { "Authorization": `Bearer ${apiKey}`, "Content-Type": "application/json" },
      body: JSON.stringify({ from: Deno.env.get("DIGEST_FROM") || "Dashboard SIP <onboarding@resend.dev>", to, subject: m.subject, html: m.html }),
    });
    const txt = (await r.text()).slice(0, 300);
    await db.from("sync_log").insert({ job: "feedback-digest", ok: r.ok, note: r.ok ? `terkirim: ${m.n} baru` : `gagal ${r.status}: ${txt}` });
    return out({ ok: r.ok, sent: r.ok, n: m.n, status: r.status }, r.ok ? 200 : 502);
  } catch (e) {
    await db.from("sync_log").insert({ job: "feedback-digest", ok: false, note: String(e).slice(0, 300) });
    return out({ ok: false, error: String(e) }, 500);
  }
});
