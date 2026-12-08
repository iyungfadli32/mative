import { getSupabaseServerClient } from "@/lib/supabase/server";
import { PlanningShell } from "@/features/planning/components/PlanningShell";
import { getCallerBrandScope } from "@/features/planning/context";
import { listWorkspaceMembers } from "@/features/planning/queries";
import { can } from "@/lib/permissions";
import type { WorkspaceRole } from "@/lib/permissions";
import {
  AI_ACCESS_DENIED_ID,
  AI_FEATURES,
  AI_TABLES_UNAVAILABLE_ID,
} from "@/features/ai/constants";
import { getAiSettings } from "@/features/ai/settings";
import {
  getAiDailyUsage,
  listAiContextCampaigns,
  listAiContextItems,
  listAiGenerations,
} from "@/features/ai/queries";
import { AiSetupState } from "@/features/ai/components/AiSetupState";
import { AiActionForm } from "@/features/ai/components/AiActionForm";
import { getAiAdapter, NULL_PROVIDER_ID } from "@/features/ai/adapter";
import { AiGenerationsLog } from "@/features/ai/components/AiGenerationsLog";
import { AiSettingsForm } from "@/features/ai/components/AiSettingsForm";

export const metadata = { title: "AI" };

/**
 * Asisten AI — app/(app)/ai/page.tsx (P8-02/8.4/8.11).
 * AI NONAKTIF (Keputusan #11): halaman menampilkan setup state yang
 * jujur, BUKAN hasil palsu. Peran tanpa use_ai (approver, viewer_client)
 * ditolak tegas — RLS juga menutup lognya.
 */
export default async function AiPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const sp = await searchParams;
  const workspaceParam = typeof sp.workspace === "string" ? sp.workspace : undefined;
  // R-5/R4: filter log (fitur/aktor) + paginasi — divalidasi di AiContent.
  const aiFeatureParam = typeof sp.aiFeature === "string" ? sp.aiFeature : "";
  const aiActorParam = typeof sp.aiActor === "string" ? sp.aiActor : "all";
  const aiPageParam = typeof sp.aiPage === "string" ? Number.parseInt(sp.aiPage, 10) : 1;
  return (
    <PlanningShell
      requestedWorkspaceId={workspaceParam}
      title="Asisten AI"
      description="Draft AI terstruktur dengan review manusia — ide, brief, draft, repurpose, checklist, rangkuman feedback, dan rangkuman campaign. Tanpa auto-publish/auto-approve."
    >
      {(ctx) => (
        <AiContent
          workspaceId={ctx.workspace.workspaceId}
          role={ctx.role as WorkspaceRole}
          aiFeatureParam={aiFeatureParam}
          aiActorParam={aiActorParam}
          aiPageParam={Number.isFinite(aiPageParam) && aiPageParam > 0 ? aiPageParam : 1}
        />
      )}
    </PlanningShell>
  );
}

async function AiContent({
  workspaceId,
  role,
  aiFeatureParam,
  aiActorParam,
  aiPageParam,
}: {
  workspaceId: string;
  role: WorkspaceRole;
  aiFeatureParam: string;
  aiActorParam: string;
  aiPageParam: number;
}) {
  const supabase = await getSupabaseServerClient();
  if (!supabase) return <p className="text-sm">Supabase belum dikonfigurasi.</p>;
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user) return <p className="text-sm">Anda harus masuk dulu.</p>;
  if (!can(role, "use_ai")) {
    return (
      <div
        role="alert"
        className="rounded-2xl border border-[var(--mt-amber-500)] bg-[var(--mt-surface)] p-4 text-sm"
      >
        ⚠️ {AI_ACCESS_DENIED_ID}
      </div>
    );
  }
  const aiFeature = (AI_FEATURES as readonly string[]).includes(aiFeatureParam)
    ? aiFeatureParam
    : "";
  const [usageRes, members] = await Promise.all([
    getAiDailyUsage(supabase, workspaceId),
    listWorkspaceMembers(supabase, workspaceId),
  ]);
  const memberOptions = members.map((m) => ({ userId: m.userId, displayName: m.displayName }));
  const aiActor =
    aiActorParam !== "all" && memberOptions.some((m) => m.userId === aiActorParam)
      ? aiActorParam
      : "all";
  const generationsRes = await listAiGenerations(supabase, workspaceId, {
    limit: 20,
    offset: (aiPageParam - 1) * 20,
    feature: aiFeature === "" ? undefined : aiFeature,
    actorUserId: aiActor === "all" ? null : aiActor,
  });
  if (!usageRes.ok || !generationsRes.ok) {
    return (
      <div
        role="alert"
        className="rounded-2xl border border-[var(--mt-amber-500)] bg-[var(--mt-surface)] p-4 text-sm"
      >
        ⚠️ {AI_TABLES_UNAVAILABLE_ID}
      </div>
    );
  }
  const settings = await getAiSettings(supabase, workspaceId);
  // S8 - Campaign di-scope ke brand pemanggil (fail-closed).
  const brandScope = await getCallerBrandScope(workspaceId, user.id);
  const [itemsRes, campaignsRes] = await Promise.all([
    listAiContextItems(supabase, workspaceId),
    listAiContextCampaigns(supabase, workspaceId, brandScope),
  ]);
  const canManageSettings = role === "owner" || role === "admin";
  const aiAdapter = getAiAdapter();
  const aiAvailable = aiAdapter.providerId !== NULL_PROVIDER_ID;
  return (
    <div className="flex flex-col gap-6">
      <AiSetupState
        settings={settings}
        usage={{ used: usageRes.data, limit: settings.dailyLimit }}
        providerId={aiAdapter.providerId}
      />
      <AiActionForm
        workspaceId={workspaceId}
        items={itemsRes.ok ? itemsRes.data : []}
        campaigns={campaignsRes.ok ? campaignsRes.data : []}
        disabled={!aiAvailable}
      />
      <AiGenerationsLog
        generations={generationsRes.data.rows}
        total={generationsRes.data.total}
        page={aiPageParam}
        feature={aiFeature}
        actor={aiActor}
        members={memberOptions}
        workspaceId={workspaceId}
        canCleanup={canManageSettings}
      />
      {canManageSettings ? (
        <AiSettingsForm workspaceId={workspaceId} settings={settings} />
      ) : (
        <p className="text-sm text-[var(--mt-text-muted)]">
          Pengaturan AI hanya bisa diubah owner/admin workspace ini.
        </p>
      )}
    </div>
  );
}
