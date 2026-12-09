/**
 * Unit test logika draf ScriptEditor — tests/script-editor-draft.test.ts (P0-6).
 * Murni (tanpa DB/DOM): penjaga mount-clobber (P0-6b) + nilai awal (null → "").
 */
import { describe, expect, it } from "vitest";
import { shouldSkipScriptDraftSave } from "@/features/production/script-draft";

describe("shouldSkipScriptDraftSave (P0-6b)", () => {
  const initial = JSON.stringify({
    script: "",
    caption: "",
    cta: "",
    creativeNotes: "",
  });
  const edited = JSON.stringify({
    script: "baru",
    caption: "",
    cta: "",
    creativeNotes: "",
  });

  it("lewati simpan saat banner draf menunggu dan pengguna belum mengetik", () => {
    expect(shouldSkipScriptDraftSave(true, initial, initial)).toBe(true);
  });

  it("jangan lewati bila pengguna sudah mengetik (ketikan menggantikan draf)", () => {
    expect(shouldSkipScriptDraftSave(true, edited, initial)).toBe(false);
  });

  it("jangan lewati bila tidak ada banner draf", () => {
    expect(shouldSkipScriptDraftSave(false, initial, initial)).toBe(false);
    expect(shouldSkipScriptDraftSave(false, edited, initial)).toBe(false);
  });
});
