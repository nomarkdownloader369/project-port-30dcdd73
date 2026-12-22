import { parseHTML } from "linkedom";
import { harvestedVideoSchema, publicUrl, type HarvestedVideo } from "./harvester";
export function parseDuration(value: unknown): number | null {
  if (typeof value === "number") return value > 0 && value <= 86400 ? Math.floor(value) : null;
  if (typeof value !== "string") return null;
  const m = value.match(/^PT(?:(\d+)H)?(?:(\d+)M)?(?:(\d+(?:\.\d+)?)S)?$/);
  if (!m) return null; const n = Number(m[1] ?? 0) * 3600 + Number(m[2] ?? 0) * 60 + Number(m[3] ?? 0); return n > 0 && n <= 86400 ? Math.floor(n) : null;
}
export function extractCatalog(html: string, base: string, limit: number) {
  const { document } = parseHTML(html.slice(0, 2_000_000));
  return [...new Set([...document.querySelectorAll("a[href]")].flatMap(a => { try { const u = publicUrl.safeParse(new URL(a.getAttribute("href") ?? "", base).href); return u.success && new URL(u.data).hostname === new URL(base).hostname && u.data !== base ? [u.data] : []; } catch { return []; } }))].slice(0, limit);
}
export function extractVideos(html: string, base: string, autoDetect: boolean): HarvestedVideo[] {
  const { document } = parseHTML(html.slice(0, 2_000_000));
  const meta = (key: string) => document.querySelector(`meta[property="${key}"],meta[name="${key}"]`)?.getAttribute("content") ?? "";
  const resolve = (value: unknown): string | null => { if (typeof value !== "string" || !value) return null; try { const p = publicUrl.safeParse(new URL(value, base).href); return p.success ? p.data : null; } catch { return null; } };
  const rows: HarvestedVideo[] = [];
  function add(value: Record<string, unknown>) {
    const embed = resolve(value["embedUrl"]); if (!embed) return;
    const thumbnail = Array.isArray(value["thumbnailUrl"]) ? value["thumbnailUrl"][0] : value["thumbnailUrl"];
    const date = typeof value["uploadDate"] === "string" && Number.isFinite(Date.parse(value["uploadDate"])) ? new Date(value["uploadDate"]).toISOString() : null;
    const p = harvestedVideoSchema.safeParse({ title: String(value["name"] ?? meta("og:title") ?? document.title).slice(0,150) || document.title, description: String(value["description"] ?? meta("description")).slice(0,3000), embedUrl: embed, thumbnailUrl: resolve(thumbnail) ?? resolve(meta("og:image")), durationSeconds: parseDuration(value["duration"]), uploadDate: date });
    if (p.success && !rows.some(r => r.embedUrl === p.data.embedUrl)) rows.push(p.data);
  }
  function visit(v: unknown, depth = 0) {
    if (depth > 12 || rows.length >= 20 || !v || typeof v !== "object") return;
    if (Array.isArray(v)) { v.slice(0,100).forEach(x => visit(x, depth+1)); return; }
    const o = v as Record<string, unknown>; const type = o["@type"];
    if (type === "VideoObject" || Array.isArray(type) && type.includes("VideoObject")) add(o);
    Object.values(o).slice(0,100).forEach(x => visit(x, depth+1));
  }
  for (const script of [...document.querySelectorAll('script[type="application/ld+json"]')].slice(0,20)) { try { visit(JSON.parse(script.textContent ?? "")); } catch { /* malformed source metadata is not executable */ } }
  if (autoDetect) {
    const og = meta("og:video:iframe") || meta("og:video:url") || meta("og:video");
    if (og) add({ embedUrl: og, name: meta("og:title") || document.title });
    for (const frame of [...document.querySelectorAll("iframe[src]")].slice(0,20)) { const src = resolve(frame.getAttribute("src")); if (src && /(?:embed|player|\/e\/)/i.test(new URL(src).pathname) && !/(?:ads|doubleclick|analytics)/i.test(src)) add({ embedUrl: src, name: meta("og:title") || document.title }); }
  }
  return rows.slice(0,20);
}
