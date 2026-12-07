"use client";

import {
  createContext,
  useCallback,
  useContext,
  useMemo,
  useRef,
  useState,
} from "react";
import type { ReactNode } from "react";

import { cn } from "@/lib/utils";

export type ToastKind = "success" | "error";

/**
 * Nada satu jenis toast: peran live-region, ikon, dan warna.
 * Fungsi murni — galat selalu rose-gelap, sukses selalu teal-gelap (S-9/S-2).
 */
export function toastTone(kind: ToastKind) {
  if (kind === "success") {
    return {
      role: "status",
      icon: "✓",
      iconLabel: "Berhasil",
      className: "border-teal-800 bg-teal-700 text-white",
    };
  }
  return {
    role: "alert",
    icon: "!",
    iconLabel: "Gagal",
    className: "border-rose-800 bg-rose-700 text-white",
  };
}

export type StatusTone = {
  role: "status" | "alert";
  className: string;
};

/**
 * Nada pesan status inline: peran live-region dan warna pembeda
 * (sukses teal-gelap, galat rose-gelap). Fungsi murni (S-9/S-2).
 */
export function statusTone(ok: boolean): StatusTone {
  return ok
    ? { role: "status", className: "border-teal-200 bg-teal-50 text-teal-800" }
    : { role: "alert", className: "border-rose-200 bg-rose-50 text-[var(--mt-rose-700)]" };
}

/** Pesan status inline dengan warna pembeda sukses/galat. */
export function StatusMessage({
  ok,
  children,
  className,
}: {
  ok: boolean;
  children: ReactNode;
  className?: string;
}) {
  const tone = statusTone(ok);
  return (
    <p
      role={tone.role}
      className={cn(
        "rounded-lg border px-2 py-1 text-sm font-medium",
        tone.className,
        className,
      )}
    >
      {children}
    </p>
  );
}

type ToastItem = {
  id: number;
  kind: ToastKind;
  message: string;
};

type ToastApi = {
  success: (message: string) => void;
  error: (message: string) => void;
};

const ToastContext = createContext<ToastApi | null>(null);

/** Pakai di dalam <ToastProvider> (dipasang di root layout). */
export function useToast(): ToastApi {
  const context = useContext(ToastContext);
  if (!context) {
    throw new Error("useToast harus dipakai di dalam <ToastProvider>.");
  }
  return context;
}

const TOAST_DURATION_MS = 6000;

/**
 * Penyedia toast global: satu tempat tampil yang konsisten
 * (pojok kanan bawah), sukses vs galat dibedakan ikon + warna +
 * peran live-region (status/assertive). Toast bertahan melewati
 * revalidasi karena provider hidup di root layout (S-9/S-2).
 */
export function ToastProvider({ children }: { children: ReactNode }) {
  const [toasts, setToasts] = useState<ToastItem[]>([]);
  const nextIdRef = useRef(1);
  const dismiss = useCallback((id: number) => {
    setToasts((items) => items.filter((item) => item.id !== id));
  }, []);
  const show = useCallback(
    (kind: ToastKind, message: string) => {
      const id = nextIdRef.current;
      nextIdRef.current += 1;
      setToasts((items) => [...items.slice(-2), { id, kind, message }]);
      window.setTimeout(() => dismiss(id), TOAST_DURATION_MS);
    },
    [dismiss],
  );
  const api = useMemo<ToastApi>(
    () => ({
      success: (message: string) => show("success", message),
      error: (message: string) => show("error", message),
    }),
    [show],
  );
  return (
    <ToastContext.Provider value={api}>
      {children}
      <div
        aria-live="off"
        className="pointer-events-none fixed bottom-4 right-4 z-50 flex w-[min(92vw,22rem)] flex-col gap-2"
      >
        {toasts.map((toast) => {
          const tone = toastTone(toast.kind);
          return (
            <div
              key={toast.id}
              role={tone.role}
              className={cn(
                "pointer-events-auto flex items-start gap-2 rounded-xl border px-3 py-2 text-sm shadow-lg",
                tone.className,
              )}
            >
              <span
                aria-hidden="true"
                className="flex h-5 w-5 shrink-0 items-center justify-center rounded-full bg-white/20 text-xs font-bold"
              >
                {tone.icon}
              </span>
              <span className="min-w-0 flex-1">
                <span className="sr-only">{tone.iconLabel}: </span>
                {toast.message}
              </span>
              <button
                type="button"
                onClick={() => dismiss(toast.id)}
                aria-label="Tutup pemberitahuan"
                className="shrink-0 rounded px-1 font-bold hover:bg-white/20"
              >
                ×
              </button>
            </div>
          );
        })}
      </div>
    </ToastContext.Provider>
  );
}
