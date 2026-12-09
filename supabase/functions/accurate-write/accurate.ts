// Klien API Accurate Online. Kunci diambil dari Edge Function Secrets.
// Versi accurate-write: bisa POST (hanya dipakai untuk menyimpan Pesanan Penjualan dari web).
const TOKEN = Deno.env.get("ACCURATE_API_TOKEN") ?? "";
const SECRET = Deno.env.get("ACCURATE_SIGNATURE_SECRET") ?? "";
let HOST: string | null = null;

async function headers() {
  const ts = String(Date.now());
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(SECRET), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const sig = new Uint8Array(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(ts)));
  return { Authorization: "Bearer " + TOKEN, "X-Api-Timestamp": ts, "X-Api-Signature": btoa(String.fromCharCode(...sig)), Accept: "application/json" };
}

// deno-lint-ignore no-explicit-any
async function call(url: string, method = "GET", hop = 0, tries = 0, body?: string): Promise<any> {
  const h: Record<string, string> = await headers();
  if (body !== undefined) h["Content-Type"] = "application/x-www-form-urlencoded";
  const res = await fetch(url, { method, headers: h, body, redirect: "manual" });
  if ([301, 302, 307, 308].includes(res.status) && hop < 3) {
    let next = res.headers.get("location");
    try { const j = await res.json(); next = j.endpoint ?? next; } catch (_) { /* */ }
    if (next) {
      const nu = new URL(next, url);
      if (url.includes("/accurate/api/")) HOST = nu.origin; // host database pindah
      return call(nu.toString(), method, hop + 1, tries, body);
    }
  }
  if ((res.status === 429 || res.status >= 500) && tries < 3 && body === undefined) {
    await new Promise((r) => setTimeout(r, 1500 * (tries + 1)));
    return call(url, method, hop, tries + 1, body);
  }
  const text = await res.text();
  // deno-lint-ignore no-explicit-any
  let json: any = null;
  try { json = JSON.parse(text); } catch (_) { /* */ }
  if (res.status !== 200 || !json || json.s === false) throw new Error(`Accurate ${res.status}: ${JSON.stringify(json?.d ?? json ?? text.slice(0, 150))}`);
  return json;
}

// deno-lint-ignore no-explicit-any
function findHost(o: any): string | null {
  if (!o || typeof o !== "object") return null;
  for (const [k, v] of Object.entries(o)) {
    if (k.toLowerCase() === "host" && typeof v === "string" && v.startsWith("http")) return v;
    const r = findHost(v);
    if (r) return r;
  }
  return null;
}

export async function acc(endpoint: string, params: Record<string, string | number> = {}) {
  if (!TOKEN || !SECRET) throw new Error("Secret Accurate belum diisi");
  if (!HOST) {
    HOST = findHost(await call("https://account.accurate.id/api/api-token.do", "POST"));
    if (!HOST) throw new Error("Host Accurate tidak ditemukan");
  }
  const u = new URL(HOST.replace(/\/$/, "") + "/accurate/api/" + endpoint);
  for (const [k, v] of Object.entries(params)) u.searchParams.set(k, String(v));
  return call(u.toString());
}

// "31/01/2026" -> "2026-01-31"
export function isoDate(s: string | null | undefined): string | null {
  if (!s) return null;
  const m = String(s).match(/^(\d{1,2})\/(\d{1,2})\/(\d{4})/);
  if (m) return `${m[3]}-${m[2].padStart(2, "0")}-${m[1].padStart(2, "0")}`;
  const d = new Date(s);
  return isNaN(+d) ? null : d.toISOString().slice(0, 10);
}

// POST form ke Accurate. Tidak diulang otomatis kalau gagal (supaya pesanan tidak dobel).
// Mengembalikan status + isi jawaban apa adanya, tidak melempar error.
export async function accPost(endpoint: string, form: Record<string, string | number | boolean>) {
  if (!TOKEN || !SECRET) throw new Error("Secret Accurate belum diisi");
  if (!HOST) {
    HOST = findHost(await call("https://account.accurate.id/api/api-token.do", "POST"));
    if (!HOST) throw new Error("Host Accurate tidak ditemukan");
  }
  const body = new URLSearchParams();
  for (const [k, v] of Object.entries(form)) body.set(k, String(v));
  const h: Record<string, string> = { ...(await headers()), "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8" };
  const res = await fetch(HOST.replace(/\/$/, "") + "/accurate/api/" + endpoint, { method: "POST", headers: h, body: body.toString() });
  const text = await res.text();
  // deno-lint-ignore no-explicit-any
  let json: any = null;
  try { json = JSON.parse(text); } catch (_) { /* */ }
  return { status: res.status, json, text: json ? undefined : text.slice(0, 300) };
}
