import { createServerFn } from "@tanstack/react-start";
import { getRequest } from "@tanstack/react-start/server";
import { createClient } from "@supabase/supabase-js";
import { z } from "zod";
import type { Database } from "@/integrations/supabase/types";
import type { VideoSeo } from "./video-seo";
import { getVideo } from "./data";
export const getVideoSeo = createServerFn({ method: "GET" }).inputValidator((input: unknown) => z.object({ id: z.string().max(100) }).parse(input)).handler(async ({ data }) => {
  const request = getRequest(); const url = new URL(request.url);
  const forwarded = url.hostname === "localhost" ? request.headers.get("x-forwarded-host") : null;
  const origin = forwarded ? `https://${forwarded}` : url.origin;
  const canonical = `${origin}/video/${encodeURIComponent(data.id)}`;
  if (!z.string().uuid().safeParse(data.id).success) {
    const demo = getVideo(data.id);
    return { canonical, video: demo ? { title: demo.title, description: "Watch this video on JavWave.", thumbnailUrl: demo.thumb } satisfies VideoSeo : null };
  }
  const key = process.env["SUPABASE_PUBLISHABLE_KEY"]!;
  const db = createClient<Database>(process.env["SUPABASE_URL"]!, key, { auth: { persistSession: false, autoRefreshToken: false }, global: { fetch: (input, init) => { const headers = new Headers(init?.headers); if (key.startsWith("sb_") && headers.get("Authorization") === `Bearer ${key}`) headers.delete("Authorization"); headers.set("apikey", key); return fetch(input, { ...init, headers }); } } });
  const { data: video, error } = await db.from("videos").select("title,description,thumbnail_url,embed_url,created_at,duration_seconds").eq("id", data.id).eq("status", "approved").maybeSingle();
  if (error) throw new Error("Unable to load video information.");
  return { canonical, video: video ? { title: video.title, description: video.description, thumbnailUrl: video.thumbnail_url, embedUrl: video.embed_url, uploadDate: video.created_at, durationSeconds: video.duration_seconds } satisfies VideoSeo : null };
});
