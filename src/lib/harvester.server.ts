import type { SupabaseClient } from "@supabase/supabase-js";
import type { Database, Json } from "@/integrations/supabase/types";
import { z } from "zod";
import { extractCatalog, extractVideos } from "./harvester-parser.server";
import { publicUrl, type HarvestJob } from "./harvester";
type Source = Database["public"]["Tables"]["harvester_sources"]["Row"];
async function firecrawl(path: string, body?: object) {
  const key = process.env["FIRECRAWL_API_KEY"], gateway = process.env["LOVABLE_API_KEY"];
  if (!key || !gateway) throw new Error("Connect Firecrawl before syncing sources.");
  const response = await fetch(`https://connector-gateway.lovable.dev/firecrawl/v2/${path}`, { method: body ? "POST" : "GET", headers: { Authorization: `Bearer ${gateway}`, "X-Connection-Api-Key": key, "Content-Type": "application/json" }, ...(body ? { body: JSON.stringify(body) } : {}), signal: AbortSignal.timeout(4000) });
  if (!response.ok) { const detail = (await response.text()).slice(0,2000); console.error(`Firecrawl failed [${response.status}]: ${detail}`); throw new Error(`Firecrawl request failed (${response.status}). Check connection usage and permissions.`); }
  return response.json() as Promise<unknown>;
}
const jobSchema = z.object({ id: z.string().regex(/^[\w-]+$/), phase: z.enum(["listing","videos"]), urls: z.array(publicUrl) });
async function startBatch(urls: string[], phase: HarvestJob["phase"]): Promise<HarvestJob> {
  const result = z.object({ success: z.literal(true), id: z.string().regex(/^[\w-]+$/) }).parse(await firecrawl("batch/scrape", { urls, formats: ["html"], onlyMainContent: false, maxAge: 0 }));
  return { id: result.id, phase, urls };
}
export async function advanceSource(db: SupabaseClient<Database>, id: string) {
  const token = crypto.randomUUID();
  const { data: claims, error: claimError } = await db.rpc("claim_harvester_source", { _id: id, _token: token });
  if (claimError) throw new Error("Unable to acquire source sync.");
  const source = claims?.[0]; if (!source) return { pending: false, message: "Source is paused or already syncing." };
  let job = source.job ? jobSchema.parse(source.job) : null;
  const finish = async (patch: Database["public"]["Tables"]["harvester_sources"]["Update"]) => { const { error } = await db.from("harvester_sources").update({ ...patch, sync_token: null, sync_started_at: null }).eq("id", id).eq("sync_token", token); if (error) throw new Error("Unable to save sync progress."); };
  try {
    if (!job) { job = await startBatch([source.target_url], "listing"); await finish({ job: job as unknown as Json, last_error: null }); return { pending: true, message: "Catalog discovery queued." }; }
    const result = z.object({ status: z.string(), data: z.array(z.object({ html: z.string().max(2_000_000).optional(), metadata: z.object({ sourceURL: z.string().optional(), statusCode: z.number().optional() }).optional() })).default([]) }).parse(await firecrawl(`batch/scrape/${job.id}`));
    if (result.status === "failed" || result.status === "cancelled") throw new Error("Firecrawl discovery did not complete. Sync again to retry.");
    if (result.status !== "completed") { await finish({}); return { pending: true, message: "Discovery is running." }; }
    let imported = 0, skipped = 0, errors = 0, discovered = 0;
    for (const [index, doc] of result.data.slice(0,source.batch_size).entries()) {
      const base = job.urls[index] ?? source.target_url;
      if (doc.metadata?.statusCode && doc.metadata.statusCode >= 400) { errors++; continue; }
      const videos = extractVideos(doc.html ?? "", base, source.auto_detect); discovered += videos.length;
      for (const video of videos) {
        const { data: added, error } = await db.rpc("ingest_harvester_video", { _source: id, _token: token, _embed: video.embedUrl, _title: video.title, _description: video.description, _thumbnail: video.thumbnailUrl ?? "", _duration: video.durationSeconds ?? 0, _uploaded: video.uploadDate ?? new Date().toISOString() });
        if (error) errors++; else if (added) imported++; else skipped++;
      }
      if (!videos.length && job.phase === "videos") skipped++;
    }
    const patch = { discovered: source.discovered + discovered, imported: source.imported + imported, skipped: source.skipped + skipped, errors: source.errors + errors, last_error: errors ? "Some pages could not be imported. Existing videos were kept." : null };
    if (job.phase === "listing") {
      const links = extractCatalog(result.data[0]?.html ?? "", source.target_url, source.batch_size);
      if (links.length) { const next = await startBatch(links,"videos"); await finish({ ...patch, job: next as unknown as Json }); return { pending: true, message: "Video pages queued for inspection." }; }
    }
    await finish({ ...patch, job: null, last_sync_at: new Date().toISOString() });
    return { pending: false, message: `${imported} imported, ${skipped} skipped, ${errors} errors. Imports await review.` };
  } catch (error) {
    const message = error instanceof Error ? error.message : "Sync failed.";
    await finish({ errors: source.errors + 1, last_error: message, ...(message.includes("did not complete") ? { job: null } : {}) });
    throw new Error(message);
  }
}
export async function advanceScheduledSources(db: SupabaseClient<Database>) {
  const { data, error } = await db.from("harvester_sources").select("*").eq("active", true).order("last_sync_at", { ascending: true, nullsFirst: true }).limit(50);
  if (error) throw new Error("Unable to load scheduled sources.");
  const { isDue } = await import("./harvester");
  const due = data?.find((source: Source) => isDue(source, Date.now()));
  if (due) await advanceSource(db, due.id);
}
