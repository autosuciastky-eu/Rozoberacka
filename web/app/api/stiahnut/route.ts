// Stiahne pre prihláseného predajcu jeho ponuku (XML/CSV) alebo fotku z verejnej internetovej adresy.
// Prehliadač cudzie adresy čítať nesmie (CSP a CORS), preto to robí server. Ochrana proti zneužitiu:
// - len prihlásený predajca (overí sa token v Supabase), limit stiahnutí na predajcu,
// - len http/https na bežných portoch, adresa nesmie viesť do vnútornej siete (kontrola každej IP po preklade mena,
//   aj po presmerovaní – ochrana proti SSRF), najviac 3 presmerovania,
// - najviac 15 MB pri ponuke a 20 MB pri fotke, časový limit, fotka len JPEG/PNG/WebP/GIF.
import { lookup as dnsLookup } from "node:dns";
import http from "node:http";
import https from "node:https";
import net from "node:net";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";

const SB_URL = process.env.NEXT_PUBLIC_SUPABASE_URL || "";
const SB_KEY = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY || "";
const MAX = { feed: 15 * 1024 * 1024, photo: 20 * 1024 * 1024 };
const LIMIT = { feed: 20, photo: 1500 };   // za 10 minút na predajcu
const PHOTO_TYPES = ["image/jpeg", "image/png", "image/webp", "image/gif"];

const hits = new Map<string, number[]>();
function allow(key: string, max: number): boolean {
  const now = Date.now(), list = (hits.get(key) || []).filter((t) => t > now - 600_000);
  if (list.length >= max) { hits.set(key, list); return false; }
  list.push(now); hits.set(key, list);
  if (hits.size > 5000) hits.clear();
  return true;
}

/** Súkromné, lokálne a iné neverejné adresy (IPv4 aj IPv6). */
function blockedIp(ip: string): boolean {
  if (net.isIPv4(ip)) {
    const [a, b] = ip.split(".").map(Number);
    return a === 0 || a === 10 || a === 127 || a >= 224 || (a === 100 && b >= 64 && b <= 127) || (a === 169 && b === 254)
      || (a === 172 && b >= 16 && b <= 31) || (a === 192 && b === 168) || (a === 192 && b === 0) || (a === 198 && (b === 18 || b === 19));
  }
  if (net.isIPv6(ip)) {
    const x = ip.toLowerCase();
    const m = x.match(/^(?:0*:)*:?ffff:(\d+\.\d+\.\d+\.\d+)$/);
    if (m) return blockedIp(m[1]);
    // IPv4 v IPv6 zápise šestnástkovo (::ffff:7f00:1, ::7f00:1, 64:ff9b::…) – vrátiť do IPv4 a skontrolovať
    const h = x.match(/^(?:0*:)*:?(?:ffff:)?([0-9a-f]{1,4}):([0-9a-f]{1,4})$/);
    if (h && /^(?:0*:)*:?(ffff:)?[0-9a-f]{1,4}:[0-9a-f]{1,4}$/.test(x)) {
      const a = parseInt(h[1], 16), b = parseInt(h[2], 16);
      return blockedIp(`${a >> 8}.${a & 255}.${b >> 8}.${b & 255}`);
    }
    return x === "::" || x === "::1" || x.startsWith("fc") || x.startsWith("fd") || x.startsWith("fe8") || x.startsWith("fe9")
      || x.startsWith("fea") || x.startsWith("feb") || x.startsWith("ff") || x.startsWith("64:ff9b") || x.startsWith("2001:db8");
  }
  return true;
}

/** DNS preklad, ktorý odmietne neverejnú IP – použije sa priamo pri pripájaní (nedá sa obísť zmenou DNS medzi kontrolou a stiahnutím). */
const safeLookup: net.LookupFunction = (host, opts, cb) => {
  dnsLookup(host, { ...opts, all: true }, (err, addrs) => {
    if (err) return cb(err, "", 4);
    const list = (Array.isArray(addrs) ? addrs : [addrs]) as { address: string; family: number }[];
    const ok = list.filter((a) => !blockedIp(a.address));
    if (!ok.length || ok.length !== list.length) return cb(Object.assign(new Error("blocked"), { code: "EBLOCKED" }), "", 4);
    if ((opts as { all?: boolean }).all) return (cb as unknown as (e: null, a: typeof ok) => void)(null, ok);
    cb(null, ok[0].address, ok[0].family);
  });
};

function checkUrl(raw: string): URL | string {
  let u: URL;
  try { u = new URL(raw.trim()); } catch { return "Adresa nie je platná. Skopírujte celú adresu vrátane https://."; }
  if (u.protocol !== "https:" && u.protocol !== "http:") return "Adresa musí začínať https:// alebo http://.";
  if (u.username || u.password) return "Adresa nesmie obsahovať meno ani heslo.";
  if (u.port && u.port !== "80" && u.port !== "443") return "Adresa musí byť na bežnom porte (80 alebo 443).";
  const h = u.hostname.replace(/^\[|\]$/g, "");
  if (h === "localhost" || h.endsWith(".localhost") || h.endsWith(".local") || h.endsWith(".internal") || (net.isIP(h) && blockedIp(h))) return "Táto adresa nie je verejná.";
  return u;
}

type Got = { status: number; type: string; body: Buffer } | { error: string };
function get(u: URL, max: number, hops = 0): Promise<Got> {
  return new Promise((resolve) => {
    const mod = u.protocol === "https:" ? https : http;
    const req = mod.get(u, { lookup: safeLookup, timeout: 20_000, headers: { "user-agent": "autosuciastky.eu import (+https://autosuciastky.eu/pre-predajcov/import)", accept: "*/*" } }, (res) => {
      const st = res.statusCode || 0;
      if (st >= 300 && st < 400 && res.headers.location) {
        res.resume();
        if (hops >= 3) return resolve({ error: "Príliš veľa presmerovaní." });
        const next = checkUrl(new URL(res.headers.location, u).toString());
        if (typeof next === "string") return resolve({ error: next });
        return resolve(get(next, max, hops + 1));
      }
      if (st !== 200) { res.resume(); return resolve({ error: `Server vrátil chybu ${st}. Skontrolujte, či je adresa verejná (otvorí sa aj bez prihlásenia).` }); }
      const len = Number(res.headers["content-length"] || 0);
      if (len > max) { res.destroy(); return resolve({ error: `Súbor je príliš veľký (najviac ${Math.round(max / 1048576)} MB).` }); }
      const chunks: Buffer[] = []; let size = 0;
      res.on("data", (c: Buffer) => { size += c.length; if (size > max) { res.destroy(); resolve({ error: `Súbor je príliš veľký (najviac ${Math.round(max / 1048576)} MB).` }); } else chunks.push(c); });
      res.on("end", () => resolve({ status: st, type: String(res.headers["content-type"] || "").split(";")[0].trim().toLowerCase(), body: Buffer.concat(chunks) }));
      res.on("error", () => resolve({ error: "Sťahovanie sa prerušilo." }));
    });
    req.on("timeout", () => { req.destroy(); resolve({ error: "Server neodpovedal včas." }); });
    req.on("error", (e: NodeJS.ErrnoException) => resolve({ error: e.code === "EBLOCKED" ? "Táto adresa nie je verejná." : "Na adresu sa nedá pripojiť. Skontrolujte ju." }));
  });
}

/** Text ponuky v správnom kódovaní (XML deklarácia alebo hlavička, inak UTF-8; staršie systémy používajú windows-1250). */
function decode(body: Buffer, type: string): string {
  const head = body.subarray(0, 200).toString("latin1");
  const enc = (head.match(/encoding=["']([\w-]+)["']/i)?.[1] || type.match(/charset=([\w-]+)/i)?.[1] || "utf-8").toLowerCase();
  try { return new TextDecoder(enc).decode(body); } catch { return body.toString("utf8"); }
}

async function userOf(req: Request): Promise<{ id: string; forum: boolean } | null> {
  const token = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "");
  if (!token || !SB_URL) return null;
  try {
    const r = await fetch(`${SB_URL}/auth/v1/user`, { headers: { apikey: SB_KEY, authorization: `Bearer ${token}` }, cache: "no-store" });
    if (!r.ok) return null;
    const u = await r.json();
    return u?.id ? { id: String(u.id), forum: u.user_metadata?.role === "forum" } : null;
  } catch { return null; }
}

export async function POST(req: Request) {
  let body: { url?: unknown; kind?: unknown } = {};
  try { body = await req.json(); } catch {}
  const kind = body.kind === "photo" ? "photo" : "feed";
  if (typeof body.url !== "string" || body.url.length > 2000) return Response.json({ error: "Chýba adresa." }, { status: 400 });
  const user = await userOf(req);
  if (!user || user.forum) return Response.json({ error: "Najprv sa prihláste ako predajca." }, { status: 401 });
  if (!allow(kind + ":" + user.id, LIMIT[kind])) return Response.json({ error: "Príliš veľa sťahovaní naraz. Skúste o pár minút." }, { status: 429 });
  const u = checkUrl(body.url);
  if (typeof u === "string") return Response.json({ error: u }, { status: 400 });
  const g = await get(u, MAX[kind]);
  if ("error" in g) return Response.json({ error: g.error }, { status: 502 });
  if (kind === "photo") {
    const sniff = g.body[0] === 0xff && g.body[1] === 0xd8 ? "image/jpeg" : g.body.subarray(0, 4).toString("latin1") === "\x89PNG" ? "image/png"
      : g.body.subarray(8, 12).toString("latin1") === "WEBP" ? "image/webp" : g.body.subarray(0, 3).toString("latin1") === "GIF" ? "image/gif" : "";
    if (!sniff || (g.type && g.type.startsWith("image/") && !PHOTO_TYPES.includes(g.type))) return Response.json({ error: "Na adrese nie je fotka JPG, PNG ani WebP." }, { status: 415 });
    return new Response(new Uint8Array(g.body), { headers: { "content-type": sniff, "cache-control": "no-store" } });
  }
  const text = decode(g.body, g.type);
  if (!/^\s*(\uFEFF)?\s*</.test(text) && !/[;,]/.test(text.split(/\r?\n/)[0] || "")) return Response.json({ error: "Na adrese nie je súbor XML ani CSV." }, { status: 415 });
  return new Response(text, { headers: { "content-type": "text/plain; charset=utf-8", "cache-control": "no-store" } });
}
