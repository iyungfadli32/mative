"use client";

import { useRef, useState } from "react";
import { Button } from "@/components/ui/Button";
import {
  cancelAssetUploadAction,
  confirmAssetUploadAction,
  prepareAssetUploadAction,
} from "../actions";
import { ALLOWED_ASSET_MIME_TYPES, MAX_ASSET_BYTES } from "../constants";

/**
 * Form unggah aset (P3-07, jalur signed URL — perbaikan (c) K-1).
 * File TIDAK PERNAH lewat Server Action (batas body Next.js 1 MB):
 *   1. prepare → server membuat baris aset 'uploading' + signed upload URL
 *   2. browser PUT file langsung ke Storage (Supabase) lewat URL itu
 *   3. confirm → server mengunduh objek, validasi ulang isi file
 *      (magic bytes + ukuran), lalu tandai 'ready' + versi v1.
 * Jenis file dicek dari ISI file di server — ekstensi nama file tidak
 * dipercaya. Maks 10 MB (janji ini sekarang benar-benar berlaku).
 * Tanpa pemindaian virus di MVP — jangan klaim file aman dari malware.
 */
export function AssetUploadForm({ workspaceId }: { workspaceId: string }) {
  const formRef = useRef<HTMLFormElement>(null);
  const fileRef = useRef<HTMLInputElement>(null);
  const [pending, setPending] = useState(false);
  const [phase, setPhase] = useState("");
  const [state, setState] = useState<{ ok: boolean; message: string }>({
    ok: false,
    message: "",
  });
  // R-2 R-9: file identik yang sudah ada di pustaka — tunggu konfirmasi
  // pengguna sebelum mengunggah lagi.
  const [duplicate, setDuplicate] = useState<{ assetId: string; name: string } | null>(null);

  async function handleSubmit(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const file = fileRef.current?.files?.[0];
    if (!file) {
      setState({ ok: false, message: "Pilih file dulu." });
      return;
    }
    // Saringan awal di client (pengalaman pengguna saja — server tetap
    // memvalidasi ulang: prepare memeriksa deklarasi, confirm memeriksa isi).
    if (file.size > MAX_ASSET_BYTES) {
      setState({ ok: false, message: "File melebihi batas 10 MB." });
      return;
    }
    if (!(ALLOWED_ASSET_MIME_TYPES as readonly string[]).includes(file.type)) {
      setState({
        ok: false,
        message:
          "Jenis file tidak diizinkan. Yang diterima: PNG, JPEG, WebP, MP4, MOV, WebM, PDF (dicek dari isi file).",
      });
      return;
    }
    setPending(true);
    setState({ ok: false, message: "" });

    setPhase("Menyiapkan unggahan…");
    const prepared = await prepareAssetUploadAction({
      workspaceId,
      fileName: file.name,
      byteSize: file.size,
      mimeType: file.type,
    });
    if (!prepared.ok || !prepared.signedUrl || !prepared.assetId) {
      setState({ ok: false, message: prepared.message });
      setPending(false);
      setPhase("");
      return;
    }

    setPhase("Mengunggah file…");
    let putResponse: Response;
    try {
      putResponse = await fetch(prepared.signedUrl, {
        method: "PUT",
        body: file,
        headers: { "Content-Type": file.type },
      });
    } catch {
      setState({
        ok: false,
        message: "Gagal mengunggah file ke penyimpanan. Periksa koneksi lalu coba lagi.",
      });
      setPending(false);
      setPhase("");
      return;
    }
    if (!putResponse.ok) {
      setState({
        ok: false,
        message: "Gagal mengunggah file ke penyimpanan. Coba lagi.",
      });
      setPending(false);
      setPhase("");
      return;
    }

    setPhase("Mengonfirmasi unggahan…");
    const confirmed = await confirmAssetUploadAction({
      assetId: prepared.assetId,
      workspaceId,
    });
    // R-2 R-9: file identik sudah ada — tawarkan konfirmasi ulang, jangan
    // tandai gagal (aset tetap 'uploading' agar bisa dikonfirmasi lagi).
    if (confirmed.duplicateOf) {
      setDuplicate({ assetId: prepared.assetId, name: confirmed.duplicateOf.name });
      setPending(false);
      setPhase("");
      return;
    }
    setState({ ok: confirmed.ok, message: confirmed.message });
    if (confirmed.ok) formRef.current?.reset();
    setPending(false);
    setPhase("");
  }

  const confirmDuplicate = async () => {
    if (!duplicate) return;
    setPending(true);
    setPhase("Mengonfirmasi unggahan...");
    const confirmed = await confirmAssetUploadAction({
      assetId: duplicate.assetId,
      workspaceId,
      allowDuplicate: true,
    });
    setDuplicate(null);
    setState({ ok: confirmed.ok, message: confirmed.message });
    if (confirmed.ok) formRef.current?.reset();
    setPending(false);
    setPhase("");
  };

  // P1-15: "Batal" menghapus unggahan yang menggantung (baris 'uploading'
  // + objek Storage) lewat server, bukan sekadar menutup dialog — sebelum
  // perbaikan ini barisnya tetap di pustaka tanpa jalan keluar.
  const cancelDuplicate = async () => {
    if (!duplicate) return;
    setPending(true);
    setPhase("Membatalkan unggahan...");
    const cancelled = await cancelAssetUploadAction({
      assetId: duplicate.assetId,
      workspaceId,
    });
    setDuplicate(null);
    setState({ ok: cancelled.ok, message: cancelled.message });
    if (cancelled.ok) formRef.current?.reset();
    setPending(false);
    setPhase("");
  };

  return (
    <form ref={formRef} onSubmit={handleSubmit} className="flex flex-col gap-3">
      <label className="flex flex-col gap-1.5 text-sm font-medium">
        Pilih file (PNG, JPEG, WebP, MP4, MOV, WebM, PDF — maks 10 MB)
        <input
          ref={fileRef}
          type="file"
          name="file"
          required
          accept="image/png,image/jpeg,image/webp,video/mp4,video/quicktime,video/webm,application/pdf"
          className="rounded-[10px] border border-[var(--mt-border)] bg-[var(--mt-surface)] px-3 py-2 text-sm"
        />
      </label>
      <p className="text-xs text-[var(--mt-text-muted)]">
        File disimpan privat di bucket mative-assets; hanya bisa dibuka lewat tautan bertanda tangan
        1 jam. Batas {Math.round(MAX_ASSET_BYTES / 1024 / 1024)} MB per file. File tidak dipindai
        virus — unggah hanya file dari sumber tepercaya.
      </p>
      {pending && phase ? <p className="text-sm">{phase}</p> : null}
      {state.message ? (
        <p role={state.ok ? "status" : "alert"} className="text-sm">
          {state.message}
        </p>
      ) : null}
      {duplicate ? (
        <div className="rounded-xl border border-[var(--mt-border)] p-3">
          <p className="text-sm">
            File ini sudah ada di pustaka sebagai {duplicate.name}. Unggah lagi sebagai aset baru,
            atau batalkan.
          </p>
          <div className="mt-2 flex gap-2">
            <Button
              type="button"
              size="sm"
              loading={pending}
              onClick={() => void confirmDuplicate()}
            >
              Unggah lagi
            </Button>
            <Button type="button" size="sm" variant="ghost" onClick={cancelDuplicate}>
              Batal
            </Button>
          </div>
        </div>
      ) : null}
      <Button type="submit" loading={pending}>
        Unggah aset
      </Button>
    </form>
  );
}
