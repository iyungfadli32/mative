"use client";

import { useEffect, useId, useRef, type ReactNode } from "react";
import { getFocusableElements, trapTabKey, type FocusableElement } from "./focusTrap";
import { cn } from "@/lib/utils";
import { Button } from "@/components/ui/Button";

/**
 * Dialog — aksesibel: role="dialog", aria-modal, Escape menutup,
 * fokus awal ke tombol tutup. Dipakai untuk konfirmasi + form pendek.
 */
export function Dialog({
  open,
  onClose,
  title,
  description,
  children,
  initialFocusRef,
}: {
  open: boolean;
  onClose: () => void;
  title: string;
  description?: string;
  children: ReactNode;
  /** Elemen yang menerima fokus awal saat dialog dibuka; bila tidak diisi, fokus ke tombol tutup (S-9/S-5). */
  initialFocusRef?: { readonly current: HTMLElement | null };
}) {
  const closeRef = useRef<HTMLButtonElement>(null);
  const panelRef = useRef<HTMLDivElement>(null);
  const triggerRef = useRef<HTMLElement | null>(null);
  // (h) R-3: id stabil untuk deskripsi agar dirujuk aria-describedby.
  const descriptionId = useId();

  // Fokus awal ke initialFocusRef (bila diisi) atau tombol tutup; saat
  // ditutup, fokus kembali ke pemicu (H-1).
  useEffect(() => {
    if (!open) return;
    triggerRef.current = document.activeElement as HTMLElement | null;
    (initialFocusRef?.current ?? closeRef.current)?.focus();
    return () => {
      triggerRef.current?.focus();
    };
  }, [open, initialFocusRef]);

  useEffect(() => {
    if (!open) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") onClose();
    };
    document.addEventListener("keydown", onKey);
    return () => document.removeEventListener("keydown", onKey);
  }, [open, onClose]);

  if (!open) return null;

  return (
    <div
      className="fixed inset-0 z-50 flex items-end justify-center bg-black/40 p-4 sm:items-center"
      role="presentation"
      onClick={onClose}
    >
      <div
        ref={panelRef}
        role="dialog"
        aria-modal="true"
        aria-label={title}
        aria-describedby={description ? descriptionId : undefined}
        className="w-full max-w-md rounded-2xl bg-[var(--mt-surface)] p-5 shadow-lg"
        onClick={(e) => e.stopPropagation()}
        onKeyDown={(event) => {
          if (panelRef.current) {
            trapTabKey(
              event,
              getFocusableElements(panelRef.current),
              document.activeElement as unknown as FocusableElement | null,
            );
          }
        }}
      >
        <div className="flex items-start justify-between gap-4">
          <div>
            <h2 className="text-lg font-semibold text-[var(--mt-text)]">{title}</h2>
            {description ? (
              <p id={descriptionId} className="mt-1 text-sm text-[var(--mt-text-muted)]">
                {description}
              </p>
            ) : null}
          </div>
          <Button
            ref={closeRef}
            variant="ghost"
            size="sm"
            onClick={onClose}
            aria-label="Tutup dialog"
          >
            ✕
          </Button>
        </div>
        <div className="mt-4">{children}</div>
      </div>
    </div>
  );
}

/**
 * Popover — panel kecil yang dibuka/tutup lewat tombol pemicu.
 * Menutup saat Escape atau klik di luar panel dan pemicu; fokus kembali
 * ke pemicu saat ditutup lewat keyboard (S-9/S-1, dulu F-08).
 * Panel adalah grup tautan/tombol biasa sehingga isinya dijangkau Tab
 * seperti tautan biasa.
 */
export function isOutsideClick(
  target: Node | null,
  container: { contains(node: Node | null): boolean } | null,
): boolean {
  if (!container || !target) return false;
  return !container.contains(target);
}

export function Popover({
  open,
  onClose,
  label,
  id,
  triggerRef,
  children,
  className,
}: {
  open: boolean;
  onClose: () => void;
  label: string;
  id?: string;
  triggerRef?: { readonly current: HTMLElement | null };
  children: ReactNode;
  className?: string;
}) {
  const panelRef = useRef<HTMLDivElement | null>(null);
  const returnFocusRef = useRef(false);
  const wasOpenRef = useRef(false);
  useEffect(() => {
    if (!open) return;
    const trigger = triggerRef?.current ?? (document.activeElement as HTMLElement | null);
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") {
        // Tutup lewat keyboard: fokus kembali ke pemicu.
        returnFocusRef.current = true;
        onClose();
      }
    };
    const onPointerDown = (e: PointerEvent) => {
      const target = e.target as Node | null;
      if (!isOutsideClick(target, panelRef.current)) return;
      // Klik pada pemicu bukan klik-di-luar: biarkan onClick pemicu yang bekerja.
      if (trigger && target && trigger.contains(target)) return;
      onClose();
    };
    document.addEventListener("keydown", onKey);
    document.addEventListener("pointerdown", onPointerDown);
    return () => {
      document.removeEventListener("keydown", onKey);
      document.removeEventListener("pointerdown", onPointerDown);
    };
  }, [open, onClose, triggerRef]);
  useEffect(() => {
    if (wasOpenRef.current && !open && returnFocusRef.current) {
      returnFocusRef.current = false;
      const trigger = triggerRef?.current ?? (document.activeElement as HTMLElement | null);
      trigger?.focus();
    }
    wasOpenRef.current = open;
  }, [open, triggerRef]);
  if (!open) return null;
  return (
    <div
      ref={panelRef}
      id={id}
      aria-label={label}
      className={cn(
        "absolute right-0 z-40 mt-2 w-64 rounded-xl border border-[var(--mt-border)]",
        "bg-[var(--mt-surface)] p-2 shadow-lg",
        className,
      )}
    >
      {children}
    </div>
  );
}
