/**
 * Prefill dari draft AI ke form buat ide / buat konten — features/ai/prefill.ts (R-5/R2).
 * Katalog menjanjikan "Salin ke form ... (prefill, submit normal)" — janji
 * itu kini diimplementasikan lewat query param, bukan JSON mentah.
 * Nilai di-encode lewat URLSearchParams; halaman tujuan membaca param
 * `prefill*` dan mengisinya sebagai nilai awal form (submit tetap normal).
 */

export type IdeaPrefill = {
  title: string;
  angle?: string;
  rationale?: string;
  channel?: string;
  pillar?: string;
};

/** /ide dengan judul + catatan + tag terisi dari satu ide draft content_ideas. */
export function buildIdeaPrefillUrl(workspaceId: string, idea: IdeaPrefill): string {
  const params = new URLSearchParams({ workspace: workspaceId });
  params.set("prefillTitle", idea.title);
  const notes = [idea.angle, idea.rationale].filter(Boolean).join(" — ");
  if (notes !== "") params.set("prefillNotes", notes);
  const tags = [idea.channel, idea.pillar].filter(Boolean).join(", ");
  if (tags !== "") params.set("prefillTags", tags);
  return `/ide?${params.toString()}`;
}

export type ContentPrefill = {
  hook?: string;
  script?: string;
  caption?: string;
  cta?: string;
  targetChannel?: string;
  targetFormat?: string;
};

/** /konten/baru dengan judul (dari hook) + script/caption/CTA terisi dari draft repurpose. */
export function buildContentPrefillUrl(workspaceId: string, draft: ContentPrefill): string {
  const params = new URLSearchParams({ workspace: workspaceId });
  if (draft.hook) params.set("prefillTitle", draft.hook);
  if (draft.script) params.set("prefillScript", draft.script);
  if (draft.caption) params.set("prefillCaption", draft.caption);
  if (draft.cta) params.set("prefillCta", draft.cta);
  const target = [draft.targetChannel, draft.targetFormat].filter(Boolean).join(" — ");
  if (target !== "") params.set("prefillNotes", `Repurpose ke ${target}`);
  return `/konten/baru?${params.toString()}`;
}
