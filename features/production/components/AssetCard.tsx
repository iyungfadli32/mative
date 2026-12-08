"use client";

import { useActionState, useRef, useState } from "react";
import { Button } from "@/components/ui/Button";
import {
  deleteAssetAction,
  detachAssetAction,
  moveAttachmentAction,
  refreshAssetSignedUrlAction,
  type ProductionActionResult,
} from "../actions";
import { AssetRetryButton } from "./AssetRetryButton";
import { AssetVersionHistory } from "./AssetVersionHistory";
import { ASSET_USAGE_ROLE_LABELS } from "../constants";
import type { Asset, AssetVersion, ContentAsset } from "../types";
import { formatInTimezone } from "@/lib/time";

/** Kartu aset di pustaka (P3-07): pratinjau lewat signed URL, metadata, hapus. */
export function AssetCard({
  asset,
  signedUrl,
  uploaderName,
  canDelete,
  workspaceId,
  versions = [],
  canUpload = false,
}: {
  asset: Asset;
  signedUrl: string | null;
  uploaderName: string | null;
  canDelete: boolean;
  workspaceId: string;
  versions?: AssetVersion[];
  canUpload?: boolean;
}) {
  const [state, formAction, pending] = useActionState(deleteAssetAction, {
    ok: false,
    message: "",
  } satisfies ProductionActionResult);
  // R-2 R-7: pratinjau memakai signed URL yang kedaluwarsa 1 jam. Simpan URL
  // di state agar bisa dimuat ulang tanpa refresh halaman; gambar yang
  // gagal dimuat memicu satu kali pemulihan otomatis.
  const [previewUrl, setPreviewUrl] = useState(signedUrl);
  const [refreshMessage, setRefreshMessage] = useState("");
  const autoRefreshedRef = useRef(false);
  const refreshPreview = async () => {
    const result = await refreshAssetSignedUrlAction({ assetId: asset.id, workspaceId });
    if (result.ok && result.signedUrl) {
      setPreviewUrl(result.signedUrl);
      setRefreshMessage("");
    } else {
      setRefreshMessage(result.message);
    }
  };
  const handlePreviewError = () => {
    if (autoRefreshedRef.current) return;
    autoRefreshedRef.current = true;
    void refreshPreview();
  };
  const isImage = asset.mime_type.startsWith("image/");
  const sizeKb = Math.max(1, Math.round(asset.byte_size / 1024));
  return (
    <li className="rounded-2xl border border-[var(--mt-border)] bg-[var(--mt-surface)] p-4">
      {isImage && previewUrl ? (
        // eslint-disable-next-line @next/next/no-img-element
        <img
          src={previewUrl}
          alt={asset.original_filename}
          className="h-40 w-full rounded-xl object-cover"
          onError={handlePreviewError}
        />
      ) : previewUrl ? (
        <a
          href={previewUrl}
          target="_blank"
          rel="noreferrer"
          className="block rounded-xl border border-[var(--mt-border)] p-4 text-center text-sm font-medium text-[var(--mt-teal-700)]"
        >
          Buka file ({asset.mime_type})
        </a>
      ) : asset.processing_status === "failed" ? (
        <p className="rounded-xl border border-[var(--mt-border)] p-4 text-center text-sm text-[var(--mt-text-muted)]">
          File gagal diunggah — unggah ulang filenya.
        </p>
      ) : asset.processing_status === "uploading" ? (
        <p className="rounded-xl border border-[var(--mt-border)] p-4 text-center text-sm text-[var(--mt-text-muted)]">
          File masih diproses — pratinjau belum tersedia.
        </p>
      ) : (
        <div className="rounded-xl border border-[var(--mt-border)] p-4 text-center">
          <p className="text-sm text-[var(--mt-text-muted)]">Tautan pratinjau kedaluwarsa.</p>
          <div className="mt-2">
            <Button type="button" size="sm" variant="ghost" onClick={() => void refreshPreview()}>
              Muat ulang pratinjau
            </Button>
          </div>
          {refreshMessage ? (
            <p role="alert" className="mt-1 text-xs text-[var(--mt-rose-700)]">
              {refreshMessage}
            </p>
          ) : null}
        </div>
      )}
      <p className="mt-2 font-medium">{asset.original_filename}</p>
      <p className="text-xs text-[var(--mt-text-muted)]">
        {asset.mime_type} · {sizeKb} KB
        {asset.width && asset.height ? ` · ${asset.width}×${asset.height}` : ""}
        {asset.processing_status !== "ready" ? ` · Status: ${asset.processing_status}` : ""}
      </p>
      <p className="mt-1 text-xs text-[var(--mt-text-muted)]">
        Diunggah {uploaderName ?? "—"} · {formatInTimezone(asset.created_at)}
      </p>
      {asset.rights_notes ? (
        <p className="mt-1 text-xs text-[var(--mt-text-muted)]">Hak pakai: {asset.rights_notes}</p>
      ) : null}
      {canDelete ? (
        <form action={formAction} className="mt-3">
          <input type="hidden" name="assetId" value={asset.id} />
          <input type="hidden" name="workspaceId" value={workspaceId} />
          <Button type="submit" size="sm" variant="ghost" loading={pending}>
            Hapus aset
          </Button>
        </form>
      ) : null}
      {state.message ? (
        <p role={state.ok ? "status" : "alert"} className="mt-2 text-sm">
          {state.message}
        </p>
      ) : null}
      {asset.processing_status === "failed" && canUpload ? (
        <div className="mt-3">
          <AssetRetryButton assetId={asset.id} workspaceId={workspaceId} />
        </div>
      ) : null}
      <AssetVersionHistory
        workspaceId={workspaceId}
        assetId={asset.id}
        currentObjectKey={asset.object_key}
        versions={versions}
        canManage={canUpload}
      />
    </li>
  );
}

/** Satu lampiran aset di tab Media editor (P3-08). */
export function ContentAssetRow({
  link,
  signedUrl,
  canEdit,
  workspaceId,
  isFirst = false,
  isLast = false,
}: {
  link: ContentAsset;
  signedUrl: string | null;
  canEdit: boolean;
  workspaceId: string;
  isFirst?: boolean;
  isLast?: boolean;
}) {
  const asset = link.asset;
  if (!asset) return null;
  const isImage = asset.mime_type.startsWith("image/");
  return (
    <li className="flex flex-wrap items-center gap-3 rounded-xl border border-[var(--mt-border)] p-3">
      {isImage && signedUrl ? (
        // eslint-disable-next-line @next/next/no-img-element
        <img
          src={signedUrl}
          alt={asset.original_filename}
          className="h-16 w-16 rounded-lg object-cover"
        />
      ) : null}
      <div className="min-w-0 flex-1">
        <p className="truncate text-sm font-medium">{asset.original_filename}</p>
        <p className="text-xs text-[var(--mt-text-muted)]">
          Peran: {ASSET_USAGE_ROLE_LABELS[link.usage_role]} · {asset.mime_type} ·{" "}
          {Math.max(1, Math.round(asset.byte_size / 1024))} KB
        </p>
      </div>
      {signedUrl && !isImage ? (
        <a
          href={signedUrl}
          target="_blank"
          rel="noreferrer"
          className="text-sm font-medium text-[var(--mt-teal-700)] underline"
        >
          Buka
        </a>
      ) : null}
      {canEdit ? (
        <>
          <MoveAttachmentButton
            linkId={link.id}
            contentItemId={link.content_item_id}
            workspaceId={workspaceId}
            direction="up"
            disabled={isFirst}
          />
          <MoveAttachmentButton
            linkId={link.id}
            contentItemId={link.content_item_id}
            workspaceId={workspaceId}
            direction="down"
            disabled={isLast}
          />
          <DetachAssetButton contentAssetId={link.id} workspaceId={workspaceId} />
        </>
      ) : null}
    </li>
  );
}

/** Tombol pindah lampiran (R-2 R-3): naik/turun satu langkah. */
export function MoveAttachmentButton({
  linkId,
  contentItemId,
  workspaceId,
  direction,
  disabled = false,
}: {
  linkId: string;
  contentItemId: string;
  workspaceId: string;
  direction: "up" | "down";
  disabled?: boolean;
}) {
  const [message, setMessage] = useState("");
  const [succeeded, setSucceeded] = useState(false);
  const [moving, setMoving] = useState(false);
  const move = async () => {
    setMoving(true);
    const result = await moveAttachmentAction({ linkId, contentItemId, workspaceId, direction });
    setMoving(false);
    setSucceeded(result.ok);
    setMessage(result.message);
  };
  return (
    <span className="inline-flex flex-col gap-1">
      <Button
        type="button"
        size="sm"
        variant="ghost"
        loading={moving}
        disabled={disabled}
        onClick={() => void move()}
      >
        {direction === "up" ? "Naik" : "Turun"}
      </Button>
      {message ? (
        <span
          role={succeeded ? "status" : "alert"}
          className={succeeded ? "text-xs text-teal-800" : "text-xs text-[var(--mt-rose-700)]"}
        >
          {message}
        </span>
      ) : null}
    </span>
  );
}

/** Tombol lepas lampiran (P3-08): melepas lampiran TIDAK menghapus file aset. */
export function DetachAssetButton({
  contentAssetId,
  workspaceId,
}: {
  contentAssetId: string;
  workspaceId: string;
}) {
  const [state, formAction, pending] = useActionState(detachAssetAction, {
    ok: false,
    message: "",
  } satisfies ProductionActionResult);
  return (
    <span className="inline-flex flex-col gap-1">
      <form action={formAction}>
        <input type="hidden" name="contentAssetId" value={contentAssetId} />
        <input type="hidden" name="workspaceId" value={workspaceId} />
        <Button type="submit" size="sm" variant="ghost" loading={pending}>
          Lepas lampiran
        </Button>
      </form>
      {state.message ? (
        <span
          role={state.ok ? "status" : "alert"}
          className={state.ok ? "text-xs text-teal-800" : "text-xs text-[var(--mt-rose-700)]"}
        >
          {state.message}
        </span>
      ) : null}
    </span>
  );
}
