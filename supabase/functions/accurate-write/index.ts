// Menulis ke Accurate (Pesanan Penjualan dari web). Hanya dipanggil terjadwal (x-cron-key).
// job=check : uji izin sales_order_save dengan permintaan simpan yang SENGAJA tidak lengkap
//             (tanpa pelanggan & barang) -> Accurate menolak, tidak ada data tersimpan.
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";
import { accPost } from "./accurate.ts";
const SECRET_KEY = (() => { try { return JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}").default; } catch (_) { return undefined; } })() ?? Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const db = createClient(Deno.env.get("SUPABASE_URL")!, SECRET_KEY);
const out = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  const key = req.headers.get("x-cron-key");
  if (!key) return out({ error: "Tidak diizinkan" }, 403);
  const { data: ok } = await db.rpc("check_cron_key", { k: key });
  if (ok !== true) return out({ error: "Tidak diizinkan" }, 403);
  // deno-lint-ignore no-explicit-any
  let body: any = {};
  try { body = await req.json(); } catch (_) { /* */ }
  try {
    if (body.job === "check") {
      const r = await accPost("sales-order/save.do", { description: "tes izin dari web SIP (tidak lengkap, harus ditolak)" });
      await db.from("sync_log").insert({ job: "write-check", ok: true, note: JSON.stringify(r).slice(0, 500) });
      return out(r);
    }
    return out({ error: "job tidak dikenal" }, 400);
  } catch (e) {
    await db.from("sync_log").insert({ job: "write-check", ok: false, note: String((e as Error).message).slice(0, 500) });
    return out({ error: String((e as Error).message) }, 500);
  }
});
