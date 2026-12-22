import { z } from "zod";
import { parseEmbed } from "./embed";
export const publicUrl = z.string().trim().max(2048).transform((url, ctx) => {
  const parsed = parseEmbed(url);
  if (!parsed.url || /\.(internal|test|invalid)$/.test(new URL(parsed.url).hostname) || new URL(parsed.url).port) { ctx.addIssue({ code: z.ZodIssueCode.custom, message: "Use a public HTTPS URL without credentials or a custom port." }); return z.NEVER; }
  const target = new URL(parsed.url); target.hash = ""; return target.href;
});
export const settingsSchema = z.object({ urls: z.array(publicUrl).min(1).max(50), autoDetect: z.boolean(), intervalHours: z.union([z.literal(2), z.literal(4), z.literal(6)]), batchSize: z.union([z.literal(5), z.literal(10), z.literal(20)]) });
export function parseSourceInput(text: string, autoDetect: boolean, intervalHours: number, batchSize: number) { return settingsSchema.parse({ urls: [...new Set(text.split(/\s+/).filter(Boolean))], autoDetect, intervalHours, batchSize }); }
export function isDue(source: { active: boolean; last_sync_at: string | null; interval_hours: number; job?: unknown }, now: number) { return source.active && (!!source.job || !source.last_sync_at || now - Date.parse(source.last_sync_at) >= source.interval_hours * 3600000); }
export const harvestedVideoSchema = z.object({ title: z.string().trim().min(1).max(150), description: z.string().max(3000), embedUrl: publicUrl, thumbnailUrl: publicUrl.nullable(), durationSeconds: z.number().int().positive().max(86400).nullable(), uploadDate: z.string().datetime({ offset: true }).nullable() });
export type HarvestedVideo = z.infer<typeof harvestedVideoSchema>;
export type HarvestJob = { id: string; phase: "listing" | "videos"; urls: string[] };
