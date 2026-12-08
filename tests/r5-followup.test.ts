/**
 * Follow-up R-5: label anggota tanpa profil di filter (mis. filter Aktor
 * log AI, filter Pemilik /ide) — harus tetap bisa dibedakan, bukan "—"
 * untuk semua anggota. Akar: akun uji A/B tidak punya baris profiles,
 * sehingga fetchWorkspaceMembers memetakan semuanya ke "—".
 */
import { describe, expect, it } from "vitest";
import { listWorkspaceMembers } from "@/features/planning/queries";

type Row = Record<string, unknown>;

function fakeClient(
  members: Array<{ user_id: string; workspace_role: string }>,
  profiles: Array<{ id: string; display_name: string | null }>,
) {
  const builder = (rows: Row[]) => ({
    select() {
      return this;
    },
    eq() {
      return this;
    },
    in() {
      return this;
    },
    then(resolve: (v: unknown) => void) {
      resolve({ data: rows, error: null });
    },
  });
  return {
    from(table: string) {
      return builder(table === "workspace_members" ? members : profiles);
    },
  };
}

describe("listWorkspaceMembers — label fallback tanpa profil", () => {
  it("memakai display_name bila ada", async () => {
    const client = fakeClient(
      [{ user_id: "11111111-1111-4111-8111-111111111111", workspace_role: "owner" }],
      [{ id: "11111111-1111-4111-8111-111111111111", display_name: "Aulia" }],
    );
    const rows = await listWorkspaceMembers(client as never, "ws-1");
    expect(rows).toEqual([
      { userId: "11111111-1111-4111-8111-111111111111", role: "owner", displayName: "Aulia" },
    ]);
  });

  it("profil tidak ada → Pengguna <8 karakter id>", async () => {
    const client = fakeClient(
      [{ user_id: "b2e98541-1162-4cc7-9835-603a217e0d1b", workspace_role: "owner" }],
      [],
    );
    const rows = await listWorkspaceMembers(client as never, "ws-2");
    expect(rows[0]?.displayName).toBe("Pengguna b2e98541");
  });

  it("display_name kosong → Pengguna <8 karakter id>", async () => {
    const client = fakeClient(
      [{ user_id: "8fb5b250-78a6-4776-b8e8-9bcedeceffa3", workspace_role: "analyst" }],
      [{ id: "8fb5b250-78a6-4776-b8e8-9bcedeceffa3", display_name: "" }],
    );
    const rows = await listWorkspaceMembers(client as never, "ws-3");
    expect(rows[0]?.displayName).toBe("Pengguna 8fb5b250");
  });
});
