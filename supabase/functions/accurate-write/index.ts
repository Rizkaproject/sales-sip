// Menulis ke Accurate (Pesanan Penjualan dari web). Hanya dipanggil terjadwal (x-cron-key).
// job=send  : kirim pesanan web yang antri -> Pesanan Penjualan Accurate (penomoran "Order WEB SIP", akhiran /WEB)
// job=check : uji izin sales_order_save dengan permintaan simpan yang SENGAJA tidak lengkap
//             (tanpa pelanggan & barang) -> Accurate menolak, tidak ada data tersimpan.
// Pengiriman TIDAK diulang otomatis: kalau jawaban Accurate tidak jelas, status jadi 'cek' supaya admin
// memastikan dulu di Accurate (mencegah pesanan dobel).
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";
import { accPost } from "./accurate.ts";
const SECRET_KEY = (() => { try { return JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}").default; } catch (_) { return undefined; } })() ?? Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const db = createClient(Deno.env.get("SUPABASE_URL")!, SECRET_KEY);
const out = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { "Content-Type": "application/json" } });
const AUTO_NUMBER_WEB = 2500; // id penomoran "Order WEB SIP" di Accurate (tipe SO)
const BUDGET_MS = 40_000;

// tanggal pesanan (WIB) -> "31/12/2026"
function accDate(iso: string) {
  const d = new Date(new Date(iso).getTime() + 7 * 3600e3).toISOString().slice(0, 10);
  return `${d.slice(8, 10)}/${d.slice(5, 7)}/${d.slice(0, 4)}`;
}

async function jobSend(t0: number) {
  let sent = 0, failed = 0, unsure = 0;
  // terputus di tengah pengiriman lebih dari 5 menit -> admin perlu cek
  await db.from("sales_orders").update({ send_status: "cek", send_error: "Pengiriman terputus. Cek dulu di Accurate apakah pesanan ini sudah masuk, sebelum kirim ulang." })
    .eq("send_status", "mengirim").lt("send_at", new Date(Date.now() - 5 * 60e3).toISOString());
  // calon pelanggan yang sudah dihubungkan ke pelanggan Accurate -> masuk antrian
  const { data: wait } = await db.from("sales_orders").select("id,prospect_id").eq("send_status", "tunggu_toko").eq("status", "baru");
  for (const w of wait ?? []) {
    const { data: p } = await db.from("prospects").select("customer_no").eq("id", w.prospect_id).maybeSingle();
    if (p?.customer_no) await db.from("sales_orders").update({ customer_no: p.customer_no, send_status: "antri" }).eq("id", w.id).eq("send_status", "tunggu_toko");
  }
  const { data: q } = await db.from("sales_orders").select("*, sales_order_lines(*)").eq("send_status", "antri").eq("status", "baru").order("id").limit(10);
  for (const o of q ?? []) {
    if (Date.now() - t0 > BUDGET_MS) break;
    // klaim: hanya satu pemanggil yang boleh mengirim pesanan ini
    const { data: claimed } = await db.from("sales_orders").update({ send_status: "mengirim", send_at: new Date().toISOString(), send_error: null })
      .eq("id", o.id).eq("send_status", "antri").select("id");
    if (!claimed?.length) continue;
    // deno-lint-ignore no-explicit-any
    const lines = (o.sales_order_lines ?? []).sort((a: any, b: any) => a.line_no - b.line_no);
    const desc = [`Pesanan web #${o.id}`, o.user_name || o.salesman, o.note].filter(Boolean).join(" - ").slice(0, 250);
    const form: Record<string, string | number | boolean> = {
      customerNo: o.customer_no, transDate: accDate(o.created_at), typeAutoNumber: AUTO_NUMBER_WEB,
      inclusiveTax: true, description: desc,
    };
    // deno-lint-ignore no-explicit-any
    lines.forEach((l: any, i: number) => {
      form[`detailItem[${i}].itemNo`] = l.item_no;
      form[`detailItem[${i}].quantity`] = Number(l.qty);
      form[`detailItem[${i}].unitPrice`] = Number(l.price);
      if (l.unit) form[`detailItem[${i}].itemUnitName`] = l.unit;
      // diskon bertingkat dikirim apa adanya ("10+5+1"), bukan angka gabungan; satu angka tetap dikirim sebagai angka
      if (l.disc_text && /^\d+(\.\d+)?(\+\d+(\.\d+)?){1,4}$/.test(String(l.disc_text))) form[`detailItem[${i}].itemDiscPercent`] = String(l.disc_text);
      else if (Number(l.disc_pct) > 0) form[`detailItem[${i}].itemDiscPercent`] = String(Number(l.disc_pct));
    });
    let r;
    try {
      if (!o.customer_no || !lines.length) throw new Error("Pesanan belum lengkap (pelanggan/barang kosong)");
      r = await accPost("sales-order/save.do", form);
    } catch (e) {
      // gagal sebelum/ketika menghubungi Accurate: belum pasti, admin cek dulu
      await db.from("sales_orders").update({ send_status: "cek", send_error: "Gagal menghubungi Accurate: " + String((e as Error).message).slice(0, 250) }).eq("id", o.id);
      unsure++; continue;
    }
    if (r.json?.s === true) {
      const rec = r.json.r ?? {};
      await db.from("sales_orders").update({
        send_status: "terkirim", send_error: rec.number ? null : "Tersimpan di Accurate, tapi nomornya tidak terbaca",
        accurate_no: rec.number ?? null, accurate_id: rec.id ?? null,
        status: "diproses", processed_at: new Date().toISOString(), processed_by: "Otomatis (web)",
      }).eq("id", o.id);
      await db.from("change_log").insert({ by_name: "Otomatis (web)", action: `mengirim pesanan #${o.id} (${o.cust_name}) ke Accurate: ${rec.number ?? "?"}` });
      sent++;
    } else if (r.status === 200 && r.json?.s === false) {
      // ditolak Accurate (validasi) -> pasti tidak tersimpan
      const msg = Array.isArray(r.json.d) ? r.json.d.join("; ") : JSON.stringify(r.json.d ?? r.json);
      await db.from("sales_orders").update({ send_status: "gagal", send_error: msg.slice(0, 300) }).eq("id", o.id);
      failed++;
    } else {
      await db.from("sales_orders").update({ send_status: "cek", send_error: `Jawaban Accurate tidak jelas (kode ${r.status}). Cek dulu di Accurate.` }).eq("id", o.id);
      unsure++;
    }
  }
  return { sent, failed, unsure };
}

Deno.serve(async (req) => {
  const key = req.headers.get("x-cron-key");
  if (!key) return out({ error: "Tidak diizinkan" }, 403);
  const { data: ok } = await db.rpc("check_cron_key", { k: key });
  if (ok !== true) return out({ error: "Tidak diizinkan" }, 403);
  const t0 = Date.now();
  // deno-lint-ignore no-explicit-any
  let body: any = {};
  try { body = await req.json(); } catch (_) { /* */ }
  try {
    if (body.job === "send") {
      const res = await jobSend(t0);
      if (res.sent || res.failed || res.unsure) await db.from("sync_log").insert({ job: "send", ok: true, note: JSON.stringify(res) });
      return out({ ok: true, ...res });
    }
    if (body.job === "check") {
      const r = await accPost("sales-order/save.do", { description: "tes izin dari web SIP (tidak lengkap, harus ditolak)" });
      await db.from("sync_log").insert({ job: "write-check", ok: true, note: JSON.stringify(r).slice(0, 500) });
      return out(r);
    }
    return out({ error: "job tidak dikenal" }, 400);
  } catch (e) {
    await db.from("sync_log").insert({ job: String(body.job ?? "write"), ok: false, note: String((e as Error).message).slice(0, 500) });
    return out({ error: String((e as Error).message) }, 500);
  }
});
