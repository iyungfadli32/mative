import { createHash } from "node:crypto";

// S2 - Provenance AI: konten kanonis draft + hash SHA-256.
// Derivasi script/caption/cta meniru persis AiDraftReview.tsx agar hash
// yang dicatat saat generasi sama dengan yang dilihat/diedit pengguna.
export type AiDraftForProvenance = {
  title?: unknown;
  objective?: unknown;
  keyPoints?: unknown;
  script?: unknown;
  caption?: unknown;
  cta?: unknown;
};

export function canonicalContent(
  feature: string,
  script: string,
  caption: string,
  cta: string,
): string {
  return JSON.stringify({ feature, script, caption, cta });
}

export function hashContent(feature: string, script: string, caption: string, cta: string): string {
  return createHash("sha256")
    .update(canonicalContent(feature, script, caption, cta), "utf8")
    .digest("hex");
}

function asString(value: unknown): string | null {
  return typeof value === "string" ? value : null;
}

export function canonicalDraftContent(
  feature: string,
  draft: AiDraftForProvenance,
): { script: string; caption: string; cta: string; canonical: string } {
  let script: string;
  let caption: string;
  if (feature === "brief") {
    const title = asString(draft.title) ?? "";
    const keyPoints = Array.isArray(draft.keyPoints)
      ? draft.keyPoints.filter((p): p is string => typeof p === "string")
      : [];
    const doubleNewline = String.fromCharCode(10, 10);
    script = [title, ...keyPoints].join(doubleNewline);
    caption = asString(draft.objective) ?? "";
  } else {
    script = asString(draft.script) ?? asString(draft.caption) ?? "";
    caption = asString(draft.caption) ?? "";
  }
  const cta = asString(draft.cta) ?? "";
  return {
    script,
    caption,
    cta,
    canonical: canonicalContent(feature, script, caption, cta),
  };
}

export function hashDraftContent(feature: string, draft: AiDraftForProvenance): string {
  const { script, caption, cta } = canonicalDraftContent(feature, draft);
  return hashContent(feature, script, caption, cta);
}
