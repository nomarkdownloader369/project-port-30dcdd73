import { createServerFn } from "@tanstack/react-start";
import { setResponseHeader } from "@tanstack/react-start/server";
import { requireSupabaseAuth } from "@/integrations/supabase/auth-middleware";
import { z } from "zod";
import type { SupabaseClient } from "@supabase/supabase-js";
import type { Database } from "@/integrations/supabase/types";
import { settingsSchema } from "./harvester";
async function admin(db: SupabaseClient<Database>, userId: string) { setResponseHeader("Cache-Control", "no-store"); const { data, error } = await db.rpc("has_role", { _user_id: userId, _role: "admin" }); if (error || !data) throw new Error("Only administrators can manage sources."); }
export const listSources = createServerFn({ method: "POST" }).middleware([requireSupabaseAuth]).inputValidator((input: unknown) => z.object({ page: z.number().int().min(1).default(1) }).parse(input)).handler(async ({ data, context }) => {
  await admin(context.supabase, context.userId); const { data: sources, count, error } = await context.supabase.from("harvester_sources").select("*", { count: "exact" }).order("created_at", { ascending: false }).order("id").range((data.page-1)*20,data.page*20-1); if (error) throw new Error("Unable to load sources."); return { sources: sources ?? [], total: count ?? 0 };
});
export const addSources = createServerFn({ method: "POST" }).middleware([requireSupabaseAuth]).inputValidator((input: unknown) => settingsSchema.parse(input)).handler(async ({ data, context }) => {
  await admin(context.supabase, context.userId); const { error } = await context.supabase.from("harvester_sources").upsert([...new Set(data.urls)].map(target_url => ({ target_url, created_by: context.userId, auto_detect: data.autoDetect, interval_hours: data.intervalHours, batch_size: data.batchSize })), { onConflict: "target_url", ignoreDuplicates: true }); if (error) throw new Error("Unable to save catalog sources."); return { ok: true };
});
export const pauseSource = createServerFn({ method: "POST" }).middleware([requireSupabaseAuth]).inputValidator((input: unknown) => z.object({ id: z.string().uuid(), active: z.boolean() }).parse(input)).handler(async ({ data, context }) => { await admin(context.supabase, context.userId); const { error } = await context.supabase.from("harvester_sources").update({ active: data.active }).eq("id",data.id); if (error) throw new Error("Unable to change source status."); return { ok: true }; });
export const syncSource = createServerFn({ method: "POST" }).middleware([requireSupabaseAuth]).inputValidator((input: unknown) => z.object({ id: z.string().uuid() }).parse(input)).handler(async ({ data, context }) => { await admin(context.supabase,context.userId); const { advanceSource } = await import("./harvester.server"); return advanceSource(context.supabase,data.id); });
