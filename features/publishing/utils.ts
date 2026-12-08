/**
 * Utilitas murni Publishing Foundation — features/publishing/utils.ts (P6-03).
 * Semua fungsi di sini PURE (tanpa I/O) dan diuji Vitest (tests/publishing.test.ts).
 * Aturan waktu (Keputusan #13 + ADR-0012 §8): semua timestamp DISIMPAN UTC;
 * konversi wall-clock ↔ UTC memakai zona placement secara EKSPLISIT lewat
 * Intl — TIDAK PERNAH memakai zona server (server berjalan di UTC, jadi
 * `new Date("2026-11-20T15:30")` akan salah 7 jam untuk pengguna WIB).
 */
import {
  PLATFORM_OFFICIAL_URLS,
  PUBLISHING_BACKOFF_MINUTES,
  PUBLISHING_MAX_ATTEMPTS,
  PUBLISHING_REMINDER_WINDOW_HOURS,
  PUBLISHING_STATUS_LABELS,
} from "./constants";
import type { PublishingJobStatus } from "./constants";
import { isValidTimezone } from "@/lib/time";

/** Offset (ms) zona IANA pada satu instan — inti konversi zona eksplisit. */
function tzOffsetMs(date: Date, timeZone: string): number {
  const parts = new Intl.DateTimeFormat("en-US", {
    timeZone,
    hour12: false,
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
    second: "2-digit",
  }).formatToParts(date);
  const get = (type: string) => Number(parts.find((p) => p.type === type)?.value ?? 0);
  // Intl dapat mengembalikan hour "24" untuk tengah malam — normalisasi.
  const asUtc = Date.UTC(
    get("year"),
    get("month") - 1,
    get("day"),
    get("hour") % 24,
    get("minute"),
    get("second"),
  );
  return asUtc - date.getTime();
}

/**
 * Wall-clock "YYYY-MM-DDTHH:mm" (sebagaimana diketik pengguna di zona
 * `timeZone`) → ISO UTC. Null bila format salah / zona tidak valid.
 * Dua iterasi offset supaya benar di sekitar transisi DST.
 */
export type ZonedWallClockIssue = "nonexistent" | "ambiguous";

type ZonedWallClockParts = {
  year: number;
  month: number;
  day: number;
  hour: number;
  minute: number;
  second: number;
};

/** Wall-clock parts of one instant in a zone (null when the zone is unknown). */
function zonedWallClockParts(date: Date, timeZone: string): ZonedWallClockParts | null {
  try {
    const parts = new Intl.DateTimeFormat("en-US", {
      timeZone,
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
      hour: "2-digit",
      minute: "2-digit",
      second: "2-digit",
      hourCycle: "h23",
    }).formatToParts(date);
    const value = (type: string) =>
      Number(parts.find((part) => part.type === type)?.value ?? Number.NaN);
    const result = {
      year: value("year"),
      month: value("month"),
      day: value("day"),
      hour: value("hour"),
      minute: value("minute"),
      second: value("second"),
    };
    if (Object.values(result).some((n) => Number.isNaN(n))) return null;
    return result;
  } catch {
    return null;
  }
}

/**
 * Resolve a wall clock in an IANA zone to one UTC instant, rejecting wall
 * clocks that do not exist (spring-forward gap) or occur twice (fall-back
 * overlap) instead of silently mapping them to a single instant. Returns
 * null for malformed input, impossible calendar dates or unknown zones.
 */
function resolveZonedWallClock(
  wallClock: string,
  timeZone: string,
): { utcMs: number } | { issue: ZonedWallClockIssue } | null {
  const match = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2}))?$/.exec(wallClock);
  if (!match) return null;
  const [, y, mo, d, h, mi, s] = match;
  const wanted: ZonedWallClockParts = {
    year: Number(y),
    month: Number(mo),
    day: Number(d),
    hour: Number(h),
    minute: Number(mi),
    second: Number(s ?? 0),
  };
  if (
    wanted.month < 1 ||
    wanted.month > 12 ||
    wanted.day < 1 ||
    wanted.day > 31 ||
    wanted.hour > 23 ||
    wanted.minute > 59 ||
    wanted.second > 59
  ) {
    return null;
  }
  const guessDate = new Date(
    Date.UTC(wanted.year, wanted.month - 1, wanted.day, wanted.hour, wanted.minute, wanted.second),
  );
  if (
    guessDate.getUTCFullYear() !== wanted.year ||
    guessDate.getUTCMonth() !== wanted.month - 1 ||
    guessDate.getUTCDate() !== wanted.day
  ) {
    return null;
  }
  try {
    const guessMs = guessDate.getTime();
    const offsets = new Set<number>();
    for (const deltaMs of [-6 * 60 * 60 * 1000, 0, 6 * 60 * 60 * 1000]) {
      offsets.add(tzOffsetMs(new Date(guessMs + deltaMs), timeZone));
    }
    const matches = new Set<number>();
    for (const offset of offsets) {
      const utcMs = guessMs - offset;
      const roundTripped = zonedWallClockParts(new Date(utcMs), timeZone);
      if (
        roundTripped &&
        roundTripped.year === wanted.year &&
        roundTripped.month === wanted.month &&
        roundTripped.day === wanted.day &&
        roundTripped.hour === wanted.hour &&
        roundTripped.minute === wanted.minute &&
        roundTripped.second === wanted.second
      ) {
        matches.add(utcMs);
      }
    }
    if (matches.size === 1) return { utcMs: [...matches][0] };
    if (matches.size === 0) return { issue: "nonexistent" };
    return { issue: "ambiguous" };
  } catch {
    return null;
  }
}

/** Wall clock that falls in a DST gap or occurs twice in the zone, or null when valid/unparseable. */
export function getZonedWallClockIssue(
  wallClock: string,
  timeZone: string,
): ZonedWallClockIssue | null {
  const resolved = resolveZonedWallClock(wallClock, timeZone);
  if (!resolved || "utcMs" in resolved) return null;
  return resolved.issue;
}

export function zonedWallClockToUtcIso(wallClock: string, timeZone: string): string | null {
  const resolved = resolveZonedWallClock(wallClock, timeZone);
  if (!resolved || !("utcMs" in resolved)) return null;
  const utc = new Date(resolved.utcMs);
  if (Number.isNaN(utc.getTime())) return null;
  return utc.toISOString();
}

/** ISO UTC → wall-clock "YYYY-MM-DDTHH:mm" di zona `timeZone` (untuk prefill input datetime-local). */
export function utcIsoToZonedWallClock(iso: string | null, timeZone: string): string {
  if (!iso) return "";
  const d = new Date(iso);
  if (Number.isNaN(d.getTime()) || !isValidTimezone(timeZone)) return "";
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone,
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
    hour12: false,
  }).formatToParts(d);
  const get = (type: string) => parts.find((p) => p.type === type)?.value ?? "";
  const hour = get("hour") === "24" ? "00" : get("hour");
  return `${get("year")}-${get("month")}-${get("day")}T${hour}:${get("minute")}`;
}

/**
 * Kunci idempotency (ASUMSI-6.2) — HARUS sama persis dengan yang dibuat
 * RPC create_publishing_job: `pub:<placement_id>:<scheduled_at UTC detik|immediate>`.
 */
export function buildIdempotencyKey(placementId: string, scheduledAtUtcIso: string | null): string {
  if (!scheduledAtUtcIso) return `pub:${placementId}:immediate`;
  const d = new Date(scheduledAtUtcIso);
  if (Number.isNaN(d.getTime())) return `pub:${placementId}:immediate`;
  return `pub:${placementId}:${d.toISOString().replace(/\.\d{3}Z$/, "Z")}`;
}

/** Backoff retry (ASUMSI-6.3) — cermin fungsi SQL publishing_backoff_minutes. */
export function backoffMinutes(attemptNumber: number): number {
  if (attemptNumber <= 1) return PUBLISHING_BACKOFF_MINUTES[0];
  if (attemptNumber === 2) return PUBLISHING_BACKOFF_MINUTES[1];
  return PUBLISHING_BACKOFF_MINUTES[2];
}

/** URL publikasi manual: http(s), tanpa spasi, maks 2048 karakter (cermin CHECK RPC confirm). */
export function isValidPublishUrl(url: string): boolean {
  const v = url.trim();
  if (v === "" || v.length > 2048 || /\s/.test(v)) return false;
  return /^https?:\/\/[^/]+/.test(v);
}

/** Zona waktu sumber kebenaran (ASUMSI-6.6): placement menang atas item. */
export function resolvePublishingTimezone(
  _itemTimezone: string | null | undefined,
  placementTimezone: string | null | undefined,
): string {
  return placementTimezone && placementTimezone.trim() !== "" ? placementTimezone : "Asia/Jakarta";
}

/** Label status 9 label Dok 08 §6 — harfiah, tanpa sinonim. */
export function publishingStatusLabel(status: string): string {
  return (PUBLISHING_STATUS_LABELS as Record<string, string>)[status] ?? status;
}

/** URL resmi "Open platform" (ASUMSI-6.5) — null = tombol TIDAK tampil. */
export function openPlatformUrl(platform: string | null | undefined): string | null {
  if (!platform) return null;
  return PLATFORM_OFFICIAL_URLS[platform] ?? null;
}

/**
 * S-9 (batch S-6): jumlah kegagalan — hanya attempt dengan
 * result_status "failed" yang dihitung, selaras dengan RPC retry
 * (bukan attempt_count yang ikut menghitung retry/cancel/published).
 */
export function countFailedAttempts(attempts: { result_status: string | null }[]): number {
  return attempts.filter((a) => a.result_status === "failed").length;
}

/** Guard transisi (cermin RPC 0020 — UI hanya cermin, RPC penegak terakhir). */
export function canRetryJob(
  status: PublishingJobStatus,
  lastErrorCode: string | null,
  failedCount: number,
): boolean {
  return (
    status === "failed" &&
    lastErrorCode === "TRANSIENT_ERROR" &&
    failedCount < PUBLISHING_MAX_ATTEMPTS
  );
}

export function canCancelJob(status: PublishingJobStatus, leaseUntil: string | null): boolean {
  if (status === "published" || status === "cancelled") return false;
  if (status === "sending") {
    // Lease aktif = sedang diproses; lease kadaluarsa = boleh batal.
    return leaseUntil === null || new Date(leaseUntil).getTime() <= Date.now();
  }
  return (
    status === "ready" ||
    status === "scheduled_locally" ||
    status === "needs_manual_action" ||
    status === "failed"
  );
}

export function canConfirmJob(status: PublishingJobStatus, leaseUntil: string | null): boolean {
  // (e) T-2(a) — konfirmasi manual diizinkan dari job failed: bila pengguna memang
  // sudah terbit manual, konfirmasi adalah satu-satunya jalan ke Published.
  if (status === "published" || status === "cancelled") return false;
  if (status === "sending") {
    return leaseUntil === null || new Date(leaseUntil).getTime() <= Date.now();
  }
  return (
    status === "ready" ||
    status === "scheduled_locally" ||
    status === "needs_manual_action" ||
    status === "failed"
  );
}

export function canRecheckJob(status: PublishingJobStatus): boolean {
  return (
    status === "ready" ||
    status === "scheduled_locally" ||
    status === "needs_manual_action" ||
    status === "sending"
  );
}

/** Lease masih aktif? (dipakai guard di atas + tampilan antrean). */
export function isLeaseActive(leaseUntil: string | null, nowMs: number = Date.now()): boolean {
  if (!leaseUntil) return false;
  return new Date(leaseUntil).getTime() > nowMs;
}

export function leaseMinutesRemaining(
  leaseUntil: string | null,
  nowMs: number = Date.now(),
): number {
  if (!leaseUntil) return 0;
  return Math.max(0, Math.ceil((new Date(leaseUntil).getTime() - nowMs) / 60000));
}

/** Job sudah jatuh tempo tapi belum diproses (pengingat Queue). */
export function isJobOverdue(
  job: { status: PublishingJobStatus; scheduled_at: string | null },
  nowMs: number = Date.now(),
): boolean {
  if (job.status !== "ready" && job.status !== "scheduled_locally") return false;
  if (!job.scheduled_at) return false;
  return new Date(job.scheduled_at).getTime() <= nowMs;
}

/** Job jatuh tempo dalam `windowHours` ke depan (pengingat Queue). */
export function isJobDueSoon(
  job: { status: PublishingJobStatus; scheduled_at: string | null },
  windowHours: number = 24,
  nowMs: number = Date.now(),
): boolean {
  if (job.status !== "ready" && job.status !== "scheduled_locally") return false;
  if (!job.scheduled_at) return false;
  const t = new Date(job.scheduled_at).getTime();
  return t > nowMs && t <= nowMs + windowHours * 3600 * 1000;
}

/**
 * Batch 4 (T-4): normalisasi tanggal ke UTC ISO. ISO ber-offset dipakai apa
 * adanya sebagai instan absolut; wall-clock polos ("YYYY-MM-DDTHH:mm" dari
 * datetime-local) dibaca di zona yang diberikan. JANGAN `new Date(v)` untuk
 * wall-clock polos -- zona server UTC menggesernya 7 jam untuk WIB (cacat
 * Phase 6, A6.2: placement menyimpan 19:53 UTC padahal pengguna maksud
 * 19:53 WIB, lalu write-back job menembakkan trigger 0014).
 */
/**
 * S-1 (batch S-6): daftar job yang "Perlu perhatian" — definisi tunggal yang
 * dipakai PublishingQueue, kartu dashboard, dan badge sidebar agar ketiganya
 * selalu sepakat. Job butuh perhatian bila berstatus needs_manual_action,
 * sudah jatuh tempo tapi belum diproses, atau jatuh tempo dalam jendela
 * pengingat (PUBLISHING_REMINDER_WINDOW_HOURS).
 */
export function getAttentionJobs<
  T extends { status: PublishingJobStatus; scheduled_at: string | null },
>(jobs: T[], nowMs: number = Date.now()): T[] {
  return jobs.filter(
    (job) =>
      job.status === "needs_manual_action" ||
      job.status === "failed" ||
      isJobOverdue(job, nowMs) ||
      isJobDueSoon(job, PUBLISHING_REMINDER_WINDOW_HOURS, nowMs),
  );
}

export function countAttentionJobs(
  jobs: { status: PublishingJobStatus; scheduled_at: string | null }[],
  nowMs: number = Date.now(),
): number {
  return getAttentionJobs(jobs, nowMs).length;
}

export function wallClockToUtcIso(
  value: string | null | undefined,
  timeZone: string,
): string | null {
  if (!value) return null;
  if (new RegExp("[zZ]$|[+-][0-9]{2}:?[0-9]{2}$").test(value)) {
    const d = new Date(value);
    return Number.isNaN(d.getTime()) ? null : d.toISOString();
  }
  return zonedWallClockToUtcIso(value, timeZone);
}
