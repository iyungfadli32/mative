"use client";

import { useActionState, useCallback, useEffect, useState, useSyncExternalStore } from "react";
import { Input } from "@/components/ui/Input";
import { Button } from "@/components/ui/Button";
import { updateScriptAction, type ProductionActionResult } from "../actions";
import { shouldSkipScriptDraftSave } from "../script-draft";

const DRAFT_EVENT = "mative-script-draft";

// Pola yang sama dengan BriefEditor (features/production/components/BriefEditor.tsx):
// draf script disimpan otomatis di localStorage dan bisa dipulihkan/dibuang.
function useScriptDraft(draftKey: string): string | null {
  const subscribe = useCallback(
    (onStoreChange: () => void) => {
      const onStorage = (e: StorageEvent) => {
        if (e.key === draftKey) onStoreChange();
      };
      window.addEventListener("storage", onStorage);
      window.addEventListener(DRAFT_EVENT, onStoreChange);
      return () => {
        window.removeEventListener("storage", onStorage);
        window.removeEventListener(DRAFT_EVENT, onStoreChange);
      };
    },
    [draftKey],
  );
  const getSnapshot = useCallback(() => {
    try {
      return localStorage.getItem(draftKey);
    } catch {
      return null;
    }
  }, [draftKey]);
  const getServerSnapshot = useCallback(() => null, []);
  return useSyncExternalStore(subscribe, getSnapshot, getServerSnapshot);
}

/**
 * Simpan draf script ke localStorage. Mengembalikan false bila gagal
 * (kuota penuh / mode privat) — pemanggil WAJIB menampilkan peringatan
 * non-blokir (paritas dengan BriefEditor, (i) R-3); sebelumnya galat
 * ditelan diam-diam (P0-6a).
 */
function saveScriptDraft(draftKey: string, values: Record<string, string>): boolean {
  try {
    localStorage.setItem(draftKey, JSON.stringify(values));
    window.dispatchEvent(new Event(DRAFT_EVENT));
    return true;
  } catch {
    return false;
  }
}

function removeScriptDraft(draftKey: string): void {
  try {
    localStorage.removeItem(draftKey);
    window.dispatchEvent(new Event(DRAFT_EVENT));
  } catch {
    // abaikan
  }
}

type ScriptValues = {
  script: string;
  caption: string;
  cta: string;
  creativeNotes: string;
};

function scriptValuesFromInitial(initial: {
  script: string | null;
  caption: string | null;
  cta: string | null;
  creativeNotes: string | null;
}): ScriptValues {
  return {
    script: initial.script ?? "",
    caption: initial.caption ?? "",
    cta: initial.cta ?? "",
    creativeNotes: initial.creativeNotes ?? "",
  };
}

/** Editor script/caption/CTA (tab Script, P3-11). Simpan = versi baru. */
export function ScriptEditor({
  workspaceId,
  contentItemId,
  initial,
  canEdit,
  baseVersion,
}: {
  workspaceId: string;
  contentItemId: string;
  initial: {
    script: string | null;
    caption: string | null;
    cta: string | null;
    creativeNotes: string | null;
  };
  canEdit: boolean;
  baseVersion: number;
}) {
  const draftKey = `mative-script-draft:${contentItemId}`;
  const initialValues = scriptValuesFromInitial(initial);
  const [values, setValues] = useState<ScriptValues>(initialValues);
  const [savedDraft, setSavedDraft] = useState<string | null>(null);
  const [draftNotice, setDraftNotice] = useState(false);
  const [draftChecked, setDraftChecked] = useState(false);
  // (P0-6a, paritas BriefEditor): true bila penyimpanan draf lokal pernah
  // gagal — tampilkan peringatan non-blokir (sekali, sampai halaman
  // dimuat ulang).
  const [draftSaveFailed, setDraftSaveFailed] = useState(false);
  const [prevInitial, setPrevInitial] = useState(initial);
  const [state, formAction, pending] = useActionState(updateScriptAction, {
    ok: false,
    message: "",
  } satisfies ProductionActionResult);
  const draft = useScriptDraft(draftKey);

  // Sinkronkan nilai bila prop initial berubah (mis. setelah simpan berhasil
  // + revalidasi): pola "adjusting state during render" (React docs).
  if (prevInitial !== initial) {
    setPrevInitial(initial);
    setValues(scriptValuesFromInitial(initial));
  }
  // Periksa draf SEKALI saat pertama kali draf tersedia (mount): tampilkan
  // pemberitahuan HANYA bila draf berbeda dari versi tersimpan.
  if (!draftChecked && draft !== null) {
    setDraftChecked(true);
    if (draft !== JSON.stringify(initialValues)) {
      setSavedDraft(draft);
      setDraftNotice(true);
    } else {
      removeScriptDraft(draftKey);
    }
  }

  // Simpan draf tiap kali nilai berubah (debounce 500 ms). Effect ini hanya
  // menulis ke external store (localStorage) — bukan ke setState, kecuali bila
  // penyimpanan gagal (P0-6a: beri tahu pengguna, jangan diam-diam).
  // P0-6b: JANGAN timpa draf yang menunggu keputusan (banner tampil) sebelum
  // pengguna mengetik apa pun — penyimpanan mount (values = initial) akan
  // menimpa draf dengan versi tersimpan, sehingga reload berikutnya tidak
  // lagi menampilkan banner dan draf hilang diam-diam. Begitu pengguna
  // mengetik, ketikannya yang disimpan (menggantikan draf lama — itu
  // keputusan sadar); memulihkan/membuang draf juga membuka kembali
  // penyimpanan normal.
  const initialValuesJson = JSON.stringify(initialValues);
  useEffect(() => {
    if (shouldSkipScriptDraftSave(draftNotice, JSON.stringify(values), initialValuesJson)) return;
    const timer = setTimeout(() => {
      if (!saveScriptDraft(draftKey, values)) setDraftSaveFailed(true);
    }, 500);
    return () => clearTimeout(timer);
  }, [values, draftKey, draftNotice, initialValuesJson]);

  const restoreDraft = () => {
    if (!savedDraft) return;
    try {
      const parsed = JSON.parse(savedDraft) as Record<string, string>;
      setValues({
        script: parsed.script ?? "",
        caption: parsed.caption ?? "",
        cta: parsed.cta ?? "",
        creativeNotes: parsed.creativeNotes ?? "",
      });
    } catch {
      // draf rusak — buang saja
    }
    setDraftNotice(false);
  };
  const discardDraft = () => {
    removeScriptDraft(draftKey);
    setSavedDraft(null);
    setDraftNotice(false);
  };

  if (!canEdit) {
    return (
      <div className="flex flex-col gap-2 text-sm">
        <p className="text-[var(--mt-text-muted)]">
          Peran Anda tidak boleh mengubah script konten ini.
        </p>
        <dl className="flex flex-col gap-2">
          <div>
            <dt className="font-medium">Script</dt>
            <dd className="whitespace-pre-wrap text-[var(--mt-text-muted)]">
              {initial.script ?? "—"}
            </dd>
          </div>
          <div>
            <dt className="font-medium">Caption</dt>
            <dd className="whitespace-pre-wrap text-[var(--mt-text-muted)]">
              {initial.caption ?? "—"}
            </dd>
          </div>
          <div>
            <dt className="font-medium">CTA</dt>
            <dd className="text-[var(--mt-text-muted)]">{initial.cta ?? "—"}</dd>
          </div>
          <div>
            <dt className="font-medium">Catatan kreatif</dt>
            <dd className="whitespace-pre-wrap text-[var(--mt-text-muted)]">
              {initial.creativeNotes ?? "—"}
            </dd>
          </div>
        </dl>
      </div>
    );
  }
  return (
    <form action={formAction} className="flex flex-col gap-3">
      <input type="hidden" name="workspaceId" value={workspaceId} />
      <input type="hidden" name="contentItemId" value={contentItemId} />
      <input type="hidden" name="baseVersion" value={baseVersion} />
      {draftSaveFailed ? (
        <p
          role="status"
          className="rounded-xl border border-[var(--mt-amber-500)] bg-[var(--mt-surface)] p-3 text-sm"
        >
          Draf lokal tidak tersimpan — periksa ruang penyimpanan. Perubahan Anda tetap aman setelah
          script disimpan sebagai versi baru.
        </p>
      ) : null}
      {draftNotice ? (
        <div
          role="alert"
          className="rounded-xl border border-[var(--mt-amber-500)] bg-[var(--mt-surface)] p-3 text-sm"
        >
          <p className="font-medium">
            Draf script yang belum tersimpan ditemukan di perangkat ini.
          </p>
          <p className="mt-1 text-[var(--mt-text-muted)]">
            Draf disimpan otomatis saat Anda mengetik. Pulihkan untuk melanjutkan, atau buang bila
            tidak diperlukan.
          </p>
          <div className="mt-2 flex gap-2">
            <Button type="button" size="sm" onClick={restoreDraft}>
              Pulihkan draf
            </Button>
            <Button type="button" size="sm" variant="secondary" onClick={discardDraft}>
              Buang draf
            </Button>
          </div>
        </div>
      ) : null}
      <label className="flex flex-col gap-1.5 text-sm font-medium">
        Script
        <textarea
          name="script"
          rows={8}
          value={values.script}
          onChange={(e) => setValues((v) => ({ ...v, script: e.target.value }))}
          maxLength={10000}
          className="rounded-[10px] border border-[var(--mt-border)] bg-[var(--mt-surface)] px-3 py-2 text-sm font-normal"
        />
      </label>
      <label className="flex flex-col gap-1.5 text-sm font-medium">
        Caption
        <textarea
          name="caption"
          rows={4}
          value={values.caption}
          onChange={(e) => setValues((v) => ({ ...v, caption: e.target.value }))}
          maxLength={5000}
          className="rounded-[10px] border border-[var(--mt-border)] bg-[var(--mt-surface)] px-3 py-2 text-sm font-normal"
        />
      </label>
      <Input
        id="script-cta"
        name="cta"
        label="CTA"
        value={values.cta}
        onChange={(e) => setValues((v) => ({ ...v, cta: e.target.value }))}
        maxLength={300}
      />
      <label className="flex flex-col gap-1.5 text-sm font-medium">
        Catatan kreatif
        <textarea
          name="creativeNotes"
          rows={3}
          value={values.creativeNotes}
          onChange={(e) => setValues((v) => ({ ...v, creativeNotes: e.target.value }))}
          maxLength={2000}
          className="rounded-[10px] border border-[var(--mt-border)] bg-[var(--mt-surface)] px-3 py-2 text-sm font-normal"
        />
      </label>
      <Input
        id="script-change-summary"
        name="changeSummary"
        label="Ringkasan perubahan (wajib — tercatat di versi baru)"
        required
        maxLength={500}
      />
      {state.message ? (
        <p role={state.ok ? "status" : "alert"} className="text-sm">
          {state.message}
        </p>
      ) : null}
      <Button type="submit" disabled={pending}>
        {pending ? "Menyimpan…" : "Simpan script"}
      </Button>
    </form>
  );
}
