import { createFileRoute } from "@tanstack/react-router";
import { authenticateCronRequest } from "@/integrations/supabase/cron-auth";
export const Route = createFileRoute("/api/public/jobs/harvest")({ server: { handlers: { POST: async ({ request }) => {
  const failure = await authenticateCronRequest(request); if (failure) return failure;
  try { const { supabaseAdmin } = await import("@/integrations/supabase/client.server"); const { advanceScheduledSources } = await import("@/lib/harvester.server"); await advanceScheduledSources(supabaseAdmin); return Response.json({ ok: true }); } catch { return Response.json({ ok: false }, { status: 503 }); }
} } } });
