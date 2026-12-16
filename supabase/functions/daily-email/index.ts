// Email ringkasan pencapaian tiap hari 17.00 WIB (cron daily-email → private.call_email). Dipasang 16 Des 2026.
// Isinya sama dengan halaman Pencapaian sales:
// omset per merek + % target merek, % target bulan & tahun (warna mengikuti target berjalan), omset hari ini.
// Pengirim email: Resend, memakai secret yang sama dengan ringkasan masukan (diisi sendiri oleh admin):
//   RESEND_API_KEY  kunci API Resend
//   DIGEST_TO       alamat penerima (boleh beberapa, pisahkan koma) — jangan ditulis di repo
//   DIGEST_FROM     opsional, default "Dashboard SIP <onboarding@resend.dev>"
// body {dry:true} = tidak mengirim, hanya mengembalikan isi email (untuk uji).
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

const SECRET_KEY = (() => { try { return JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}").default; } catch (_) { return undefined; } })() ?? Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const db = createClient(Deno.env.get("SUPABASE_URL")!, SECRET_KEY);
const out = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { "Content-Type": "application/json" } });
const log = (ok: boolean, note: string) => db.from("sync_log").insert({ job: "daily-email", ok, note: note.slice(0, 300) });
const WEB = "https://rizkaproject.github.io/sales-sip/?v=capai";
const BLN = ["Jan", "Feb", "Mar", "Apr", "Mei", "Jun", "Jul", "Agu", "Sep", "Okt", "Nov", "Des"];
const BRANDS = ["FED", "DV", "PRG", "SPR", "IM", "UT", "Legrand", "Schneider", "Simon", "Broco", "Lain"];
const GR = "#14935a", AM = "#c97a00", RD = "#d8432f", MU = "#5d6a86";

// BEGIN build
const esc = (s: unknown) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]!));
const num = (v: unknown) => Number(v) || 0;
const nid = (v: number, dg = 0) => v.toLocaleString("id-ID", { minimumFractionDigits: dg, maximumFractionDigits: dg });
const jt = (v: number) => (v ? nid(Math.round(v / 1e6)) : "–");
const pct = (x: number) => (isFinite(x) ? nid(x * 100, 2) + "%" : "–");
const ratio = (a: number, t: number) => (t ? a / t : NaN);
// hijau: target tercapai / sesuai target berjalan · oranye: ≥85% dari target berjalan · merah: di bawah itu
const pcol = (x: number, p: number) => !isFinite(x) ? MU : x >= 1 || (p > 0 && x >= p) ? GR : p > 0 && x >= p * 0.85 ? AM : p > 0 ? RD : MU;

// deno-lint-ignore no-explicit-any
function build(d: any) {
  const pace = { m: num(d.pace?.m), y: num(d.pace?.y), day: num(d.pace?.day), days: num(d.pace?.days) };
  // deno-lint-ignore no-explicit-any
  const rows = (d.rows ?? []).map((r: any) => ({ ...r, mon: num(r.mon), ytd: num(r.ytd), today: num(r.today), t_mon: num(r.t_mon), t_year: num(r.t_year) }));
  const B = BRANDS.filter((b) => rows.some((r: { brand?: Record<string, number>; bt?: Record<string, number> }) => num(r.brand?.[b]) || num(r.bt?.[b])));
  // deno-lint-ignore no-explicit-any
  const sum = (a: any[]) => {
    const o: { brand: Record<string, number>; bt: Record<string, number>; mon: number; ytd: number; today: number; t_mon: number; t_year: number } = { brand: {}, bt: {}, mon: 0, ytd: 0, today: 0, t_mon: 0, t_year: 0 };
    for (const r of a) {
      for (const b of B) { o.brand[b] = (o.brand[b] || 0) + num(r.brand?.[b]); o.bt[b] = (o.bt[b] || 0) + num(r.bt?.[b]); }
      o.mon += r.mon; o.ytd += r.ytd; o.today += r.today; o.t_mon += r.t_mon; o.t_year += r.t_year;
    }
    return o;
  };
  const T = sum(rows), xm = ratio(T.mon, T.t_mon), xy = ratio(T.ytd, T.t_year);
  const bln = BLN[num(d.month) - 1], tgl = `${pace.day} ${bln}`;
  const td = "padding:7px 10px;border-bottom:1px solid #e3e9f4;white-space:nowrap;text-align:right;font-size:13px";
  const pcell = (x: number, p: number) => `<td style="${td};font-weight:700;color:${pcol(x, p)}">${pct(x)}</td>`;
  // deno-lint-ignore no-explicit-any
  const tr = (name: string, r: any, strong = false, bg = "#fff") => {
    const cells = B.map((b) => {
      const x = ratio(num(r.brand?.[b]), num(r.bt?.[b]));
      return `<td style="${td};background:${bg}">${jt(num(r.brand?.[b]))}${isFinite(x) ? `<div style="font-size:11px;font-weight:700;color:${pcol(x, pace.m)}">${pct(x)}</div>` : ""}</td>`;
    }).join("");
    const w = strong ? "font-weight:700;" : "";
    return `<tr style="background:${bg}"><td style="${td};text-align:left;${w}background:${bg}">${esc(name)}</td>${cells}<td style="${td};${w}background:${bg}">${jt(r.mon)}</td>${pcell(ratio(r.mon, r.t_mon), pace.m)}<td style="${td};background:${bg}">${jt(r.ytd)}</td>${pcell(ratio(r.ytd, r.t_year), pace.y)}<td style="${td};background:${bg}">${r.today ? nid(r.today / 1e6, 1) : "–"}</td></tr>`;
  };
  const cabs = [...new Set(rows.map((r: { cabang?: string }) => r.cabang || "-"))] as string[];
  const body = cabs.map((c) => {
    const a = rows.filter((r: { cabang?: string }) => (r.cabang || "-") === c);
    return a.map((r: { salesman: string }) => tr(r.salesman, r)).join("") + (cabs.length > 1 ? tr("Total " + c, sum(a), true, "#f4f7fc") : "");
  }).join("") + tr("CV SIP", T, true, "#eaf2ff");
  const th = "padding:8px 10px;background:#eaf2ff;color:#14213d;font-size:12px;text-align:right;white-space:nowrap";
  const html = `<div style="font-family:Arial,sans-serif;max-width:1000px;color:#14213d">
<p style="font-size:15px">Halo,</p>
<p style="font-size:15px">Ringkasan pencapaian <b>${esc(tgl)}</b> (data sampai pukul 17.00 WIB):</p>
<ul style="font-size:15px;line-height:1.6">
<li>Omset ${esc(bln)}: <b>Rp ${nid(Math.round(T.mon / 1e6))} jt</b> — <b style="color:${pcol(xm, pace.m)}">${pct(xm)}</b> dari target bulan (target berjalan ${pct(pace.m)}, tgl ${pace.day} dari ${pace.days} hari)</li>
<li>Omset Jan–${esc(bln)}: <b>Rp ${nid(Math.round(T.ytd / 1e6))} jt</b> — <b style="color:${pcol(xy, pace.y)}">${pct(xy)}</b> dari target tahun (target berjalan ${pct(pace.y)})</li>
<li>Omset hari ini: <b>Rp ${nid(T.today / 1e6, 1)} jt</b> (faktur yang sudah masuk sampai sekarang)</li>
</ul>
<div style="overflow-x:auto"><table style="border-collapse:collapse;font-size:13px;min-width:700px">
<thead><tr><th style="${th};text-align:left" rowspan="2">Nama</th><th style="${th};text-align:center" colspan="${B.length}">Per merek (juta Rp) · % target merek</th><th style="${th};text-align:center" colspan="2">Bulan ${esc(bln)}</th><th style="${th};text-align:center" colspan="2">Tahun ${esc(String(d.year))}</th><th style="${th}" rowspan="2">Hari ini</th></tr>
<tr>${B.map((b) => `<th style="${th}">${b}</th>`).join("")}<th style="${th}">Omset</th><th style="${th}">% target</th><th style="${th}">Omset</th><th style="${th}">% target</th></tr></thead>
<tbody>${body}</tbody></table></div>
<p style="font-size:12px;color:${MU};line-height:1.6">Warna: <span style="color:${GR}">hijau</span> = target tercapai atau sesuai target berjalan · <span style="color:${AM}">oranye</span> = ≥85% dari target berjalan · <span style="color:${RD}">merah</span> = tertinggal. Omset sebelum pajak, sudah dikurangi retur. Merek dari kategori barang Accurate.</p>
<p style="font-size:14px"><a href="${WEB}">Buka dashboard (menu Pencapaian sales)</a></p>
</div>`;
  const subject = `Pencapaian ${tgl} · CV SIP: ${bln} Rp ${nid(Math.round(T.mon / 1e6))} jt${isFinite(xm) ? ` (${pct(xm)} dari target)` : ""}`;
  return { subject, html, n: rows.length };
}
// END build

Deno.serve(async (req) => {
  const key = req.headers.get("x-cron-key");
  if (!key) return out({ error: "Tidak diizinkan" }, 403);
  const { data: ok } = await db.rpc("check_cron_key", { k: key });
  if (ok !== true) return out({ error: "Tidak diizinkan" }, 403);
  // deno-lint-ignore no-explicit-any
  let body: any = {};
  try { body = await req.json(); } catch (_) { /* */ }
  try {
    const { data, error } = await db.rpc("report_data");
    if (error) throw new Error(error.message);
    const m = build(data);
    if (body.dry) return out({ ok: true, dry: true, ...m });
    const apiKey = Deno.env.get("RESEND_API_KEY");
    const to = (Deno.env.get("DIGEST_TO") ?? "").split(",").map((s) => s.trim()).filter(Boolean);
    if (!apiKey || !to.length) {
      await log(false, "RESEND_API_KEY / DIGEST_TO belum diisi");
      return out({ ok: false, error: "RESEND_API_KEY / DIGEST_TO belum diisi" }, 500);
    }
    const r = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: { "Authorization": `Bearer ${apiKey}`, "Content-Type": "application/json" },
      body: JSON.stringify({ from: Deno.env.get("DIGEST_FROM") || "Dashboard SIP <onboarding@resend.dev>", to, subject: m.subject, html: m.html }),
    });
    const txt = (await r.text()).slice(0, 300);
    await log(r.ok, r.ok ? `terkirim: ${m.n} baris` : `gagal ${r.status}: ${txt}`);
    return out({ ok: r.ok, sent: r.ok, status: r.status }, r.ok ? 200 : 502);
  } catch (e) {
    await log(false, String(e));
    return out({ ok: false, error: String(e) }, 500);
  }
});
