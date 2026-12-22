// Hapus otomatis foto calon pelanggan (bucket privat 'prospect-photos'). Dipanggil pg_cron tiap malam (x-cron-key).
// Yang dihapus: foto > 60 hari, foto calon pelanggan yang sudah dihubungkan ke Accurate, foto tanpa calon pelanggan.
// Daftarnya dari public.photo_expired(); file dihapus lewat API Storage (menghapus lewat SQL tidak menghapus file aslinya).
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";
const SECRET_KEY = (() => { try { return JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}").default; } catch (_) { return undefined; } })() ?? Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const db = createClient(Deno.env.get("SUPABASE_URL")!, SECRET_KEY);
const out = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  const key = req.headers.get("x-cron-key");
  if (!key) return out({ error: "Tidak diizinkan" }, 403);
  const { data: ok } = await db.rpc("check_cron_key", { k: key });
  if (ok !== true) return out({ error: "Tidak diizinkan" }, 403);
  try {
    const { data: names, error } = await db.rpc("photo_expired");
    if (error) throw new Error(error.message);
    const list: string[] = names ?? [];
    let removed = 0;
    for (let i = 0; i < list.length; i += 100) {
      const part = list.slice(i, i + 100);
      const { data, error: e2 } = await db.storage.from("prospect-photos").remove(part);
      if (e2) throw new Error(e2.message);
      removed += data?.length ?? 0;
      await db.rpc("photo_rows_drop", { p_names: part });
    }
    if (list.length) await db.from("sync_log").insert({ job: "photo-cleanup", ok: true, note: `dihapus ${removed} dari ${list.length} foto` });
    return out({ ok: true, found: list.length, removed });
  } catch (e) {
    await db.from("sync_log").insert({ job: "photo-cleanup", ok: false, note: String((e as Error).message).slice(0, 500) });
    return out({ error: String((e as Error).message) }, 500);
  }
});
