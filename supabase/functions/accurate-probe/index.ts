// Uji coba baca data Accurate (HANYA BACA). Dipanggil dari database dengan kunci terjadwal.
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";
import { acc } from "./accurate.ts";
const SECRET_KEY = (() => { try { return JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}").default; } catch (_) { return undefined; } })() ?? Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const db = createClient(Deno.env.get("SUPABASE_URL")!, SECRET_KEY);
const out = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { "Content-Type": "application/json" } });
Deno.serve(async (req) => {
  const key = req.headers.get("x-cron-key");
  const { data: ok } = key ? await db.rpc("check_cron_key", { k: key }) : { data: false };
  if (ok !== true) return out({ error: "Tidak diizinkan" }, 403);
  // deno-lint-ignore no-explicit-any
  const body: any = await req.json().catch(() => ({}));
  const calls = Array.isArray(body.calls) ? body.calls.slice(0, 20) : [];
  const res = [];
  for (const c of calls) {
    const ep = String(c.ep ?? "");
    if (!/^[a-z-]+\/(list|detail|get-[a-z-]+|list-[a-z-]+|[a-z-]+-history)\.do$/.test(ep)) { res.push({ ep, error: "endpoint tidak diizinkan" }); continue; }
    try { res.push({ ep, data: await acc(ep, c.params ?? {}) }); } catch (e) { res.push({ ep, error: String((e as Error).message) }); }
  }
  await db.from("accurate_probe").insert({ step: String(body.tag ?? "probe"), ok: true, status: 200, detail: res });
  return out({ ok: true, n: res.length });
});
