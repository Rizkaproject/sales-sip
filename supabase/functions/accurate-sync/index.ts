// Penarik data Accurate -> Supabase. Dipanggil terjadwal (pg_cron) atau oleh admin.
// job=list   : daftar faktur tahun berjalan (+ Nov-Des tahun lalu saat Januari) -> antrian
// job=detail : rincian faktur di antrian -> sales_lines (sedikit-sedikit, hemat CPU)
// job=items  : master barang + stok -> items (bertahap)
// job=stock  : stok per gudang + siap jual -> item_stock, items
// job=retur  : retur penjualan -> sales_lines (nilai minus, is_return)
// job=orders : Pesanan Penjualan Accurate sejak awal bulan lalu -> acc_orders (hanya baca)
// job=credit : faktur belum lunas -> ar_open, batas piutang pelanggan -> customer_limits (hanya baca)
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";
import { acc, isoDate } from "./accurate.ts";
const SECRET_KEY = (() => { try { return JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}").default; } catch (_) { return undefined; } })() ?? Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;

const db = createClient(Deno.env.get("SUPABASE_URL")!, SECRET_KEY);
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-cron-key",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const out = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...cors, "Content-Type": "application/json" } });
const NOW = new Date();
const YEAR = NOW.getFullYear();
// Di bulan Januari, faktur Nov-Des tahun lalu tetap dicek (kalau ada yang diubah)
const FROM = NOW.getMonth() === 0 ? new Date(Date.UTC(YEAR - 1, 10, 1)) : new Date(Date.UTC(YEAR, 0, 1));
const FROM_ISO = FROM.toISOString().slice(0, 10);
const FROM_ACC = `${FROM_ISO.slice(8, 10)}/${FROM_ISO.slice(5, 7)}/${FROM_ISO.slice(0, 4)}`;
const PAGE = 100;
const DETAIL_MAX = 12; // faktur per panggilan (batas CPU paket gratis)
const BUDGET_MS = 45_000;
const STOCK_WH = ["HRC", "KEN", "SBY"]; // gudang yang ditampilkan di Cek stok

async function getState(key: string) {
  const { data } = await db.from("sync_state").select("value").eq("key", key).maybeSingle();
  return data?.value ?? null;
}
async function setState(key: string, value: unknown) {
  await db.from("sync_state").upsert({ key, value, updated_at: new Date().toISOString() });
}
async function log(job: string, ok: boolean, note: string) {
  await db.from("sync_log").insert({ job, ok, note: note.slice(0, 500) });
}

// "15/12/2026 10:40:07" (WIB) -> waktu (ms)
const wib = (s: string) => {
  const m = s.match(/^(\d{2})\/(\d{2})\/(\d{4}) (\d{2}:\d{2}:\d{2})/);
  return m ? Date.parse(`${m[3]}-${m[2]}-${m[1]}T${m[4]}+07:00`) : NaN;
};

// Faktur yang diubah di Accurate dikenali dari lastUpdate (list.do tidak mengirim optLock).
async function jobList(t0: number) {
  let st = (await getState("list")) ?? { page: 1, round: 0 };
  let pages = 0, changed = 0;
  while (Date.now() - t0 < BUDGET_MS) {
    const r = await acc("sales-invoice/list.do", {
      fields: "id,number,transDate,lastUpdate", "sp.page": st.page, "sp.pageSize": PAGE, "sp.sort": "id|asc",
      "filter.transDate.op": "BETWEEN", "filter.transDate.val[0]": FROM_ACC, "filter.transDate.val[1]": `31/12/${YEAR}`,
    });
    // deno-lint-ignore no-explicit-any
    const list = (r.d ?? []).map((x: any) => ({ id: x.id, number: x.number, trans_date: isoDate(x.transDate), last_update: x.lastUpdate ?? null }))
      // deno-lint-ignore no-explicit-any
      .filter((x: any) => x.trans_date && x.trans_date >= FROM_ISO);
    if (list.length) {
      // deno-lint-ignore no-explicit-any
      const { data: old, error: e0 } = await db.from("invoice_queue").select("id,last_update,done_at").in("id", list.map((x: any) => x.id));
      if (e0) throw new Error(e0.message);
      // deno-lint-ignore no-explicit-any
      const m = new Map((old ?? []).map((o: any) => [o.id, o]));
      // deno-lint-ignore no-explicit-any
      const up: any[] = [], keep: any[] = [];
      for (const x of list) {
        const o = m.get(x.id);
        // belum pernah dicatat lastUpdate-nya: tarik ulang hanya kalau diubah sesudah rinciannya ditarik
        const beda = !o || (x.last_update != null && (o.last_update != null ? o.last_update !== x.last_update
          : o.done_at != null && wib(x.last_update) > Date.parse(o.done_at) - 10 * 60e3));
        if (beda) up.push({ ...x, status: "pending", seen_at: new Date().toISOString(), claimed_at: null });
        else if (x.last_update != null && o.last_update == null) keep.push(x);
      }
      for (const rows of [up, keep]) {
        if (!rows.length) continue;
        const { error } = await db.from("invoice_queue").upsert(rows);
        if (error) throw new Error(error.message);
      }
      changed += up.length;
      // deno-lint-ignore no-explicit-any
      await db.from("invoice_queue").update({ seen_round: st.round ?? 0 }).in("id", list.map((x: any) => x.id));
    }
    pages++;
    if (st.page >= (r.sp?.pageCount ?? st.page) || !(r.d ?? []).length) {
      // faktur yang 2 putaran berturut-turut tidak muncul = sudah dihapus di Accurate
      const R = st.round ?? 0;
      const { data: gone } = await db.from("invoice_queue").select("id").lt("seen_round", R - 1).gte("trans_date", FROM_ISO).limit(500);
      // deno-lint-ignore no-explicit-any
      const ids = (gone ?? []).map((g: any) => g.id);
      if (ids.length) { await db.from("sales_lines").delete().in("accurate_invoice_id", ids); await db.from("invoice_queue").delete().in("id", ids); }
      st = { page: 1, round: R + 1, lastFull: new Date().toISOString(), total: r.sp?.rowCount, removed: ids.length };
      break;
    }
    st.page++;
  }
  await setState("list", st);
  return { pages, changed, next: st };
}

// nomor baris unik per faktur (kalau seq dobel/kosong, pakai urutan)
const lineSeen = new Set<string>();
function lineNo(seq: unknown, i: number) {
  const n = seq == null ? 100000 + i : Number(seq);
  const k = `${lineSeenKey}|${n}`;
  if (lineSeen.has(k)) return 100000 + i;
  lineSeen.add(k); return n;
}
let lineSeenKey = "";
async function jobDetail(t0: number) {
  let done = 0, failed = 0, lines = 0;
  const { data: q } = await db.rpc("claim_invoices", { n: DETAIL_MAX });
  // deno-lint-ignore no-explicit-any
  for (const id of (q ?? []).map((v: any) => Number(typeof v === "object" ? Object.values(v)[0] : v))) {
    if (Date.now() - t0 > BUDGET_MS) break;
    try {
      const d = (await acc("sales-invoice/detail.do", { id })).d;
      lineSeenKey = "i" + id;
      const date = isoDate(d.transDate);
      // deno-lint-ignore no-explicit-any
      const rows = (d.detailItem ?? []).map((x: any, i: number) => ({
        accurate_invoice_id: id, invoice_no: d.number, line_no: lineNo(x.seq, i), trans_date: date,
        customer: d.customer?.name ?? null, city: d.customer?.shipAddress?.city ?? null,
        customer_id: d.customer?.id ?? null, customer_salesman: d.customer?.salesman?.name ?? null,
        salesman: x.salesmanName || d.masterSalesmanName || d.customer?.salesman?.name || null,
        item_no: x.item?.no != null ? String(x.item.no) : null, item_name: x.item?.name ?? x.detailName ?? null,
        qty: Number(x.quantity ?? 0) * Number(x.unitRatio ?? 1),
        amount: Number(x.salesAmount ?? x.totalPrice ?? 0), total_price: x.totalPrice ?? null, dpp_amount: x.dppAmount ?? null,
        unit_price: x.unitPrice ?? null, warehouse: x.warehouse?.name ?? null, synced_at: new Date().toISOString(),
      }));
      // faktur yang ditarik ULANG: catat kalau nilainya berubah
      const { data: q0 } = await db.from("invoice_queue").select("done_at,last_update").eq("id", id).maybeSingle();
      const { data: lama } = q0?.done_at ? await db.from("sales_lines").select("amount").eq("accurate_invoice_id", id) : { data: null };
      await db.from("sales_lines").delete().eq("accurate_invoice_id", id);
      if (rows.length) {
        const { error } = await db.from("sales_lines").insert(rows);
        if (error) throw new Error(error.message);
      }
      await db.from("invoice_queue").update({ status: "done", error: null, done_at: new Date().toISOString() }).eq("id", id)
        .not("claimed_at", "is", null); // kalau diubah lagi saat ditarik, tetap antri
      if (lama) {
        // deno-lint-ignore no-explicit-any
        const sum = (a: any[]) => a.reduce((t, x) => t + Number(x.amount ?? 0), 0);
        const lamaT = sum(lama), baruT = sum(rows);
        if (Math.abs(baruT - lamaT) >= 1) {
          await db.from("invoice_changes").insert({ invoice_id: id, number: d.number, trans_date: date, changed_at: q0?.last_update ?? null, old_amount: lamaT, new_amount: baruT });
        }
      }
      done++; lines += rows.length;
    } catch (e) {
      failed++;
      await db.from("invoice_queue").update({ status: "error", error: String((e as Error).message).slice(0, 300) }).eq("id", id);
    }
  }
  return { done, failed, lines };
}

// Retur penjualan: sedikit per bulan, jadi tiap jalan cek semua retur tahun berjalan
async function jobRetur(t0: number) {
  // deno-lint-ignore no-explicit-any
  const all: any[] = [];
  for (let page = 1; page < 50; page++) {
    const r = await acc("sales-return/list.do", {
      fields: "id,number,transDate,lastUpdate", "sp.page": page, "sp.pageSize": PAGE, "sp.sort": "id|asc",
      "filter.transDate.op": "BETWEEN", "filter.transDate.val[0]": FROM_ACC, "filter.transDate.val[1]": `31/12/${YEAR}`,
    });
    all.push(...(r.d ?? []));
    if (page >= (r.sp?.pageCount ?? page) || !(r.d ?? []).length) break;
  }
  const { data: old } = await db.from("return_sync").select("id,last_update");
  // deno-lint-ignore no-explicit-any
  const m = new Map((old ?? []).map((o: any) => [o.id, o.last_update]));
  let done = 0, lines = 0;
  for (const x of all) {
    if (Date.now() - t0 > BUDGET_MS) break;
    if (m.has(x.id) && m.get(x.id) === (x.lastUpdate ?? null)) continue;
    const d = (await acc("sales-return/detail.do", { id: x.id })).d;
    lineSeenKey = "r" + x.id;
    const date = isoDate(d.transDate);
    const cab = String(d.invoice?.number ?? "").match(/\/([A-Z]+)$/)?.[1];
    const no = cab ? `${d.number}/${cab}` : d.number;
    // deno-lint-ignore no-explicit-any
    const rows = (d.detailItem ?? []).map((l: any, i: number) => ({
      accurate_invoice_id: -x.id, invoice_no: no, line_no: lineNo(l.seq, i), trans_date: date, is_return: true,
      customer: d.customer?.name ?? null, city: d.customer?.shipAddress?.city ?? null,
      customer_id: d.customer?.id ?? null, customer_salesman: d.customer?.salesman?.name ?? null,
      salesman: l.salesmanName || d.masterSalesmanName || d.customer?.salesman?.name || null,
      item_no: l.item?.no != null ? String(l.item.no) : null, item_name: l.item?.name ?? l.detailName ?? null,
      qty: -Number(l.quantity ?? 0) * Number(l.unitRatio ?? 1),
      amount: -Number(l.returnAmount ?? 0), total_price: l.totalPrice != null ? -Number(l.totalPrice) : null,
      dpp_amount: l.dppAmount != null ? -Number(l.dppAmount) : null, unit_price: l.unitPrice ?? null,
      warehouse: l.warehouse?.name ?? null, synced_at: new Date().toISOString(),
    }));
    await db.from("sales_lines").delete().eq("accurate_invoice_id", -x.id);
    if (rows.length) { const { error } = await db.from("sales_lines").insert(rows); if (error) throw new Error(error.message); }
    await db.from("return_sync").upsert({ id: x.id, last_update: x.lastUpdate ?? null, number: d.number, trans_date: date });
    done++; lines += rows.length;
  }
  // retur yang sudah dihapus di Accurate
  // deno-lint-ignore no-explicit-any
  const ids = new Set(all.map((x: any) => x.id));
  // deno-lint-ignore no-explicit-any
  const gone = (old ?? []).map((o: any) => o.id).filter((id: number) => !ids.has(id));
  if (gone.length && all.length) {
    await db.from("sales_lines").delete().in("accurate_invoice_id", gone.map((g: number) => -g));
    await db.from("return_sync").delete().in("id", gone);
  }
  return { total: all.length, done, lines, removed: gone.length, lastFull: done === 0 ? new Date().toISOString() : undefined };
}

async function jobItems(t0: number) {
  let st = (await getState("items")) ?? { phase: "items", page: 1 };
  let pages = 0;
  while (Date.now() - t0 < BUDGET_MS) {
    if (st.phase === "items") {
      const r = await acc("item/list.do", { fields: "id,no,name,itemType,itemCategory", "sp.page": st.page, "sp.pageSize": PAGE, "sp.sort": "id|asc" });
      // deno-lint-ignore no-explicit-any
      const rows = (r.d ?? []).map((x: any) => ({ no: String(x.no), accurate_id: x.id, name: x.name, item_type: x.itemType, category: x.itemCategory?.name ?? null, synced_at: new Date().toISOString() }));
      if (rows.length) await db.from("items").upsert(rows);
      pages++;
      if (st.page >= (r.sp?.pageCount ?? st.page) || !rows.length) st = { phase: "stock", page: 1 };
      else st.page++;
    } else {
      const r = await acc("item/list-stock.do", { "sp.page": st.page, "sp.pageSize": PAGE });
      // deno-lint-ignore no-explicit-any
      const rows = (r.d ?? []).map((x: any) => ({ no: String(x.no), accurate_id: x.id, name: x.name, quantity: x.quantity, synced_at: new Date().toISOString() }));
      if (rows.length) await db.from("items").upsert(rows);
      pages++;
      if (st.page >= (r.sp?.pageCount ?? st.page) || !rows.length) { st = { phase: "items", page: 1, lastFull: new Date().toISOString() }; break; }
      st.page++;
    }
  }
  await setState("items", st);
  return { pages, next: st };
}

// Stok per gudang + stok siap jual untuk semua barang (bertahap, satu putaran ±5 menit)
async function jobStock(t0: number) {
  // deno-lint-ignore no-explicit-any
  let st: any = (await getState("stock")) ?? { phase: "start" };
  let pages = 0;
  while (Date.now() - t0 < BUDGET_MS) {
    if (st.phase === "start") {
      const w = await acc("warehouse/list.do", { "sp.pageSize": 100, fields: "name,suspended" });
      // deno-lint-ignore no-explicit-any
      st = { phase: "wh", wh: (w.d ?? []).filter((x: any) => !x.suspended && STOCK_WH.includes(x.name)).map((x: any) => x.name), wi: 0, page: 1, started: new Date().toISOString() };
      continue;
    }
    if (st.phase === "wh") {
      if (st.wi >= st.wh.length) { st = { ...st, phase: "avail", page: 1 }; continue; }
      const name = st.wh[st.wi];
      const r = await acc("item/list-stock.do", { "sp.page": st.page, "sp.pageSize": PAGE, warehouseName: name });
      const now = new Date().toISOString();
      // deno-lint-ignore no-explicit-any
      const rows = (r.d ?? []).map((x: any) => ({ item_no: String(x.no), warehouse: name, qty: Number(x.quantity ?? 0), synced_at: now }));
      if (rows.length) await db.from("item_stock").upsert(rows);
      pages++;
      if (st.page >= (r.sp?.pageCount ?? st.page) || !rows.length) { st.wi++; st.page = 1; } else st.page++;
      continue;
    }
    // phase avail: stok siap jual
    const r = await acc("item/list.do", { fields: "no,availableToSell,suspended,unit1,unit2,ratio2,unitPrice,defaultDiscount", "sp.page": st.page, "sp.pageSize": PAGE, "sp.sort": "id|asc" });
    const now = new Date().toISOString();
    // deno-lint-ignore no-explicit-any
    const rows = (r.d ?? []).map((x: any) => ({
      no: String(x.no), available: Number(x.availableToSell ?? 0), stock_at: now, suspended: !!x.suspended,
      unit: x.unit1?.name ?? null, unit2: x.unit2?.name ?? null, ratio2: x.unit2 ? Number(x.ratio2 ?? 0) || null : null,
      // harga jual per satuan dasar (unit 1) dari data barang Accurate, untuk form pesanan sales
      unit_price: x.unitPrice != null ? Number(x.unitPrice) : null,
      // diskon default barang di Accurate (teks, bisa bertingkat "10+5"), terisi otomatis di form pesanan
      default_disc: x.defaultDiscount ? String(x.defaultDiscount) : null,
    }));
    if (rows.length) await db.from("items").upsert(rows);
    pages++;
    if (st.page >= (r.sp?.pageCount ?? st.page) || !rows.length) { st = { phase: "start", lastFull: now }; break; }
    st.page++;
  }
  await setState("stock", st);
  return { pages, phase: st.phase, wi: st.wi, lastFull: st.lastFull };
}

// Pesanan Penjualan Accurate (hanya baca) sejak awal bulan lalu -> acc_orders.
// Satu putaran membaca ulang semua halaman, jadi perubahan status ikut terbarui.
// Pesanan yang 2 putaran tidak muncul = dihapus di Accurate; yang lebih lama dari jendela dibuang.
async function jobOrders(t0: number) {
  const d = new Date(Date.UTC(YEAR, NOW.getMonth() - 1, 1));
  const fromIso = d.toISOString().slice(0, 10);
  const fromAcc = `${fromIso.slice(8, 10)}/${fromIso.slice(5, 7)}/${fromIso.slice(0, 4)}`;
  // deno-lint-ignore no-explicit-any
  let st: any = (await getState("orders")) ?? { page: 1, round: 0 };
  let pages = 0, rowsN = 0;
  while (Date.now() - t0 < BUDGET_MS) {
    const r = await acc("sales-order/list.do", {
      fields: "id,number,transDate,customer,totalAmount,status,statusName,poNumber,description,percentShipped",
      "sp.page": st.page, "sp.pageSize": PAGE, "sp.sort": "id|desc",
      "filter.transDate.op": "BETWEEN", "filter.transDate.val[0]": fromAcc, "filter.transDate.val[1]": `31/12/${YEAR + 1}`,
    });
    const now = new Date().toISOString();
    // deno-lint-ignore no-explicit-any
    const rows = (r.d ?? []).map((x: any) => ({
      id: x.id, number: x.number, trans_date: isoDate(x.transDate),
      customer_id: x.customer?.id ?? null, customer_no: x.customer?.customerNo ?? null, customer: x.customer?.name ?? null,
      total: Number(x.totalAmount ?? 0), status: x.status ?? null, status_name: x.statusName ?? null,
      po_number: x.poNumber ?? null, description: x.description ?? null,
      pct_shipped: x.percentShipped != null ? Number(x.percentShipped) : null, seen_round: st.round ?? 0, synced_at: now,
    }));
    if (rows.length) {
      const { error } = await db.from("acc_orders").upsert(rows);
      if (error) throw new Error(error.message);
      rowsN += rows.length;
    }
    pages++;
    if (st.page >= (r.sp?.pageCount ?? st.page) || !rows.length) {
      const R = st.round ?? 0;
      const { count: gone } = await db.from("acc_orders").delete({ count: "exact" }).lt("seen_round", R - 1);
      const { count: old } = await db.from("acc_orders").delete({ count: "exact" }).lt("trans_date", fromIso);
      st = { page: 1, round: R + 1, lastFull: now, total: r.sp?.rowCount, removed: (gone ?? 0) + (old ?? 0) };
      break;
    }
    st.page++;
  }
  await setState("orders", st);
  return { pages, rows: rowsN, next: st, lastFull: st.page === 1 ? st.lastFull : undefined };
}

// Batas piutang: faktur belum lunas (ar_open) lalu batas per pelanggan (customer_limits), bertahap.
// Satu putaran membaca semua halaman; yang tidak muncul lagi di putaran itu = sudah lunas / dihapus.
async function jobCredit(t0: number) {
  // deno-lint-ignore no-explicit-any
  let st: any = (await getState("credit")) ?? { phase: "ar", page: 1, round: 1 };
  let pages = 0, rowsN = 0;
  while (Date.now() - t0 < BUDGET_MS) {
    const now = new Date().toISOString();
    if (st.phase === "ar") {
      const r = await acc("sales-invoice/list.do", {
        fields: "id,number,transDate,dueDate,primeOwing,customer", "filter.outstanding": "true",
        "sp.page": st.page, "sp.pageSize": PAGE, "sp.sort": "id|asc",
      });
      // deno-lint-ignore no-explicit-any
      const rows = (r.d ?? []).map((x: any) => ({
        id: x.id, customer_id: x.customer?.id ?? null, number: x.number, trans_date: isoDate(x.transDate),
        due_date: isoDate(x.dueDate), owing: Number(x.primeOwing ?? 0), seen_round: st.round, synced_at: now,
      }));
      if (rows.length) { const { error } = await db.from("ar_open").upsert(rows); if (error) throw new Error(error.message); rowsN += rows.length; }
      pages++;
      if (st.page >= (r.sp?.pageCount ?? st.page) || !rows.length) {
        if (r.sp?.rowCount != null) await db.from("ar_open").delete().lt("seen_round", st.round);
        st = { ...st, phase: "cust", page: 1, arTotal: r.sp?.rowCount };
      } else st.page++;
      continue;
    }
    const r = await acc("customer/list.do", {
      fields: "id,customerNo,customerLimitAge,customerLimitAgeValue,customerLimitAmount,customerLimitAmountValue,groupCustomerLimit,balanceList",
      "sp.page": st.page, "sp.pageSize": PAGE, "sp.sort": "id|asc",
    });
    // deno-lint-ignore no-explicit-any
    const rows = (r.d ?? []).map((x: any) => ({
      customer_id: x.id, customer_no: x.customerNo ?? null,
      age_on: !!x.customerLimitAge, age_days: x.customerLimitAgeValue != null ? Number(x.customerLimitAgeValue) : null,
      amt_on: !!x.customerLimitAmount, amt: x.customerLimitAmountValue != null ? Number(x.customerLimitAmountValue) : null,
      group_limit: !!x.groupCustomerLimit,
      // deno-lint-ignore no-explicit-any
      balance: Array.isArray(x.balanceList) ? x.balanceList.reduce((a: number, b: any) => a + Number(b.balance ?? 0), 0) : null,
      seen_round: st.round, synced_at: now,
    }));
    if (rows.length) { const { error } = await db.from("customer_limits").upsert(rows); if (error) throw new Error(error.message); rowsN += rows.length; }
    pages++;
    if (st.page >= (r.sp?.pageCount ?? st.page) || !rows.length) {
      if (r.sp?.rowCount != null) await db.from("customer_limits").delete().lt("seen_round", st.round);
      st = { phase: "ar", page: 1, round: st.round + 1, lastFull: now, arTotal: st.arTotal, custTotal: r.sp?.rowCount };
      break;
    }
    st.page++;
  }
  await setState("credit", st);
  return { pages, rows: rowsN, next: st, lastFull: st.phase === "ar" && st.page === 1 ? st.lastFull : undefined };
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  const t0 = Date.now();
  // izin: kunci terjadwal, atau user admin
  const key = req.headers.get("x-cron-key");
  let allowed = false;
  if (key) { const { data } = await db.rpc("check_cron_key", { k: key }); allowed = data === true; }
  if (!allowed) {
    const jwt = (req.headers.get("Authorization") ?? "").replace("Bearer ", "");
    const { data: u } = await db.auth.getUser(jwt);
    if (u?.user) {
      const { data: p } = await db.from("profiles").select("role").eq("id", u.user.id).single();
      allowed = p?.role === "admin";
    }
  }
  if (!allowed) return out({ error: "Tidak diizinkan" }, 403);
  // deno-lint-ignore no-explicit-any
  let body: any = {};
  try { body = await req.json(); } catch (_) { /* */ }
  const job = body.job ?? "detail";
  try {
    const res = job === "list" ? await jobList(t0) : job === "items" ? await jobItems(t0) : job === "stock" ? await jobStock(t0) : job === "retur" ? await jobRetur(t0) : job === "orders" ? await jobOrders(t0) : job === "credit" ? await jobCredit(t0) : await jobDetail(t0);
    if ((job !== "detail" && job !== "stock" && job !== "orders" && job !== "credit") || res.done || res.failed || res.lastFull) await log(job, true, JSON.stringify(res));
    return out({ ok: true, job, ...res });
  } catch (e) {
    await log(job, false, String((e as Error).message));
    return out({ ok: false, error: String((e as Error).message) }, 500);
  }
});
