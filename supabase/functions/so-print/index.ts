// Data satu Pesanan Penjualan dari Accurate untuk dicetak PDF di web. HANYA BACA.
// Hanya pembuat pesanan, admin dan manager; hanya pesanan yang sudah ada di Accurate. Harga modal tidak dikirim.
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
  const { data: u } = await db.auth.getUser((req.headers.get("Authorization") ?? "").replace("Bearer ", ""));
  if (!u?.user) return out({ error: "Belum login" }, 401);
  // deno-lint-ignore no-explicit-any
  let body: any = {};
  try { body = await req.json(); } catch (_) { /* */ }
  const { data: o } = await db.from("sales_orders").select("user_id, salesman, accurate_id, status").eq("id", Number(body.id) || 0).maybeSingle();
  const { data: p } = await db.from("profiles").select("role").eq("id", u.user.id).maybeSingle();
  if (!o || (o.user_id !== u.user.id && !["admin", "manager"].includes(p?.role))) return out({ error: "Pesanan tidak ditemukan" }, 404);
  if (!o.accurate_id || o.status === "batal") return out({ error: "Pesanan ini belum ada di Accurate" }, 400);
  try {
    const d = (await acc("sales-order/detail.do", { id: o.accurate_id })).d;
    return out({
      number: d.number, date: d.transDate, shipDate: d.shipDate, term: d.paymentTerm?.name ?? "", fob: d.fob?.name ?? "",
      shipment: d.shipment?.name ?? "", po: d.poNumber ?? "", customer: d.customer?.name ?? "", address: d.toAddress ?? "",
      // deno-lint-ignore no-explicit-any
      salesman: d.detailItem?.find((l: any) => l.salesmanName)?.salesmanName || o.salesman || "",
      note: d.description ?? "", subTotal: d.subTotal ?? 0, discount: d.cashDiscount ?? 0, taxRate: d.tax1Rate ?? 0,
      tax: d.tax1Amount ?? 0, expense: d.totalExpense ?? 0, total: d.totalAmount ?? 0,
      // deno-lint-ignore no-explicit-any
      lines: (d.detailItem ?? []).map((l: any) => ({ code: l.item?.no ?? "", name: l.detailName ?? "", qty: l.quantity, price: l.unitPrice, disc: l.itemDiscPercent ?? "", total: l.totalPrice })),
    });
  } catch (e) {
    return out({ error: String((e as Error).message).slice(0, 200) }, 502);
  }
});
