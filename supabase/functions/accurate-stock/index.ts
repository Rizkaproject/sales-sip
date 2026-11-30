// Stok real time satu barang dari Accurate (total + per gudang). Untuk semua user yang login.
// Tidak mengirim harga modal/HPP ke browser.
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";
import { acc } from "../accurate-sync/accurate.ts";
const SECRET_KEY = (() => { try { return JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}").default; } catch (_) { return undefined; } })() ?? Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;

const db = createClient(Deno.env.get("SUPABASE_URL")!, SECRET_KEY);
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const out = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...cors, "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  const jwt = (req.headers.get("Authorization") ?? "").replace("Bearer ", "");
  const { data: u } = await db.auth.getUser(jwt);
  if (!u?.user) return out({ error: "Belum login" }, 401);
  // deno-lint-ignore no-explicit-any
  let body: any = {};
  try { body = await req.json(); } catch (_) { /* */ }
  const no = String(body.no ?? "").trim();
  if (!no) return out({ error: "Kode barang kosong" }, 400);
  try {
    const { data: it } = await db.from("items").select("accurate_id").eq("no", no).maybeSingle();
    const d = (await acc("item/detail.do", it?.accurate_id ? { id: it.accurate_id } : { no })).d;
    const unit = d.unit1Name ?? d.unit1?.name ?? "";
    // deno-lint-ignore no-explicit-any
    const gudang = (d.detailWarehouseData ?? []).filter((w: any) => !w.suspended)
      // deno-lint-ignore no-explicit-any
      .map((w: any) => ({ nama: w.name ?? w.warehouseName, stok: Number(w.balance ?? w.unit1Quantity ?? 0), teks: w.balanceUnit ?? null }))
      // deno-lint-ignore no-explicit-any
      .filter((w: any) => w.stok !== 0);
    await db.from("items").update({ quantity: d.balance ?? null, synced_at: new Date().toISOString() }).eq("no", no);
    return out({
      no: d.no, nama: d.name, satuan: unit,
      stok: Number(d.balance ?? 0), siap_jual: Number(d.availableToSell ?? 0), stok_teks: d.balanceInUnit ?? null,
      gudang, waktu: new Date().toISOString(),
    });
  } catch (e) {
    return out({ error: String((e as Error).message).slice(0, 200) }, 502);
  }
});
