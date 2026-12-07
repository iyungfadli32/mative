/**
 * Uji Batch S-8 (AI) - tests/ai-s8-fixes.test.ts.
 * Deterministik, tanpa DB live: hash kanonis (S2), skema pengaturan (S6/S9),
 * brand scope campaign (S8), timeout adapter (S5).
 */
import { describe, expect, it } from "vitest";
import { AiTimeoutError, withAdapterTimeout } from "@/features/ai/adapter";
import { campaignInBrandScope } from "@/lib/permissions";
import { aiSettingsSchema } from "@/lib/validation/schemas";
import { hashContent, hashDraftContent } from "@/features/ai/provenance";

const WORKSPACE_ID = "11111111-1111-4111-8111-111111111111";

describe("S2 - hash kanonis provenance", () => {
  it("hashContent deterministik dan berupa SHA-256 heksadesimal 64 karakter", () => {
    const a = hashContent("content_draft", "Skrip", "Caption", "CTA");
    const b = hashContent("content_draft", "Skrip", "Caption", "CTA");
    expect(a).toBe(b);
    expect(a).toMatch(/^[0-9a-f]{64}$/);
  });

  it("hashContent berbeda bila isi berbeda", () => {
    const a = hashContent("content_draft", "Skrip A", "Caption", "CTA");
    const b = hashContent("content_draft", "Skrip B", "Caption", "CTA");
    expect(a).not.toBe(b);
  });

  it("hashDraftContent content_draft memakai script/caption/cta", () => {
    const viaDraft = hashDraftContent("content_draft", { script: "S", caption: "C", cta: "CTA" });
    const viaContent = hashContent("content_draft", "S", "C", "CTA");
    expect(viaDraft).toBe(viaContent);
  });

  it("hashDraftContent brief deterministik dan berubah bila keyPoints berubah", () => {
    const base = { title: "T", objective: "O", keyPoints: ["K1", "K2"] };
    const a = hashDraftContent("brief", base);
    const b = hashDraftContent("brief", base);
    const c = hashDraftContent("brief", { ...base, keyPoints: ["K1", "K3"] });
    expect(a).toBe(b);
    expect(a).not.toBe(c);
    expect(a).toMatch(/^[0-9a-f]{64}$/);
  });
});

describe("S6/S9 - aiSettingsSchema", () => {
  it("menolak enabled=true dengan dailyLimit=0", () => {
    const parsed = aiSettingsSchema.safeParse({
      workspaceId: WORKSPACE_ID,
      enabled: "true",
      dailyLimit: "0",
    });
    expect(parsed.success).toBe(false);
  });

  it("menerima enabled=true dengan dailyLimit=10", () => {
    const parsed = aiSettingsSchema.safeParse({
      workspaceId: WORKSPACE_ID,
      enabled: "true",
      dailyLimit: "10",
    });
    expect(parsed.success).toBe(true);
  });

  it("menerima enabled=false dengan dailyLimit=0", () => {
    const parsed = aiSettingsSchema.safeParse({
      workspaceId: WORKSPACE_ID,
      enabled: "false",
      dailyLimit: "0",
    });
    expect(parsed.success).toBe(true);
  });

  it("dailyTokenBudget kosong menjadi null", () => {
    const parsed = aiSettingsSchema.safeParse({
      workspaceId: WORKSPACE_ID,
      enabled: "false",
      dailyLimit: "10",
      dailyTokenBudget: "",
    });
    expect(parsed.success).toBe(true);
    if (parsed.success) expect(parsed.data.dailyTokenBudget).toBeNull();
  });

  it("dailyTokenBudget angka string menjadi bilangan", () => {
    const parsed = aiSettingsSchema.safeParse({
      workspaceId: WORKSPACE_ID,
      enabled: "false",
      dailyLimit: "10",
      dailyTokenBudget: "5000",
    });
    expect(parsed.success).toBe(true);
    if (parsed.success) expect(parsed.data.dailyTokenBudget).toBe(5000);
  });

  it("dailyTokenBudget negatif dan di atas maksimum ditolak", () => {
    const neg = aiSettingsSchema.safeParse({
      workspaceId: WORKSPACE_ID,
      enabled: "false",
      dailyLimit: "10",
      dailyTokenBudget: "-1",
    });
    expect(neg.success).toBe(false);
    const over = aiSettingsSchema.safeParse({
      workspaceId: WORKSPACE_ID,
      enabled: "false",
      dailyLimit: "10",
      dailyTokenBudget: "100000001",
    });
    expect(over.success).toBe(false);
  });
});

describe("S8 - campaignInBrandScope (fail-closed)", () => {
  it("scope null berarti semua brand", () => {
    expect(campaignInBrandScope(null, ["brand-a", "brand-b"])).toBe(true);
    expect(campaignInBrandScope(null, [])).toBe(true);
  });

  it("campaign terlihat bila semua brand-nya dalam scope", () => {
    expect(campaignInBrandScope(["brand-a"], ["brand-a"])).toBe(true);
    expect(campaignInBrandScope(["brand-a", "brand-b"], ["brand-a", "brand-b"])).toBe(true);
  });

  it("campaign tertutup bila ada satu brand di luar scope", () => {
    expect(campaignInBrandScope(["brand-a"], ["brand-a", "brand-b"])).toBe(false);
    expect(campaignInBrandScope(["brand-a"], ["brand-b"])).toBe(false);
  });

  it("campaign tanpa brand terlihat semua anggota", () => {
    expect(campaignInBrandScope(["brand-a"], [])).toBe(true);
    expect(campaignInBrandScope([], [])).toBe(true);
  });

  it("scope kosong menutup campaign ber-brand", () => {
    expect(campaignInBrandScope([], ["brand-a"])).toBe(false);
  });
});

describe("S5 - withAdapterTimeout", () => {
  it("AiTimeoutError bernama dan pesannya menyebut batas waktu", () => {
    const err = new AiTimeoutError(30000);
    expect(err).toBeInstanceOf(Error);
    expect(err.name).toBe("AiTimeoutError");
    expect(err.message).toContain("30000");
  });

  it("mengembalikan hasil bila adapter cepat", async () => {
    const result = await withAdapterTimeout(async () => "ok", 1000);
    expect(result).toBe("ok");
  });

  it("melempar AiTimeoutError bila adapter lambat", async () => {
    await expect(
      withAdapterTimeout(async () => {
        await new Promise<void>((resolve) => setTimeout(resolve, 200));
        return "lambat";
      }, 20),
    ).rejects.toThrow(AiTimeoutError);
  });
});
