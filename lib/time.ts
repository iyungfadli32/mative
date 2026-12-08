/**
 * Utilitas waktu — lib/time.ts
 * Aturan (Keputusan #13 + Dok 05 §1): semua timestamp DISIMPAN UTC (ISO 8601
 * berakhiran Z), dirender di timezone workspace (default Asia/Jakarta).
 * Jangan pernah menebak zona waktu dari locale browser untuk data tersimpan.
 */

export const DEFAULT_TIMEZONE = "Asia/Jakarta";

/** Format tanggal-waktu UTC -> zona workspace, label Indonesia. */
export function formatInTimezone(
  isoUtc: string,
  timeZone: string = DEFAULT_TIMEZONE,
  locale: string = "id-ID",
): string {
  const d = new Date(isoUtc);
  if (Number.isNaN(d.getTime())) return "tanggal tidak valid";
  return new Intl.DateTimeFormat(locale, {
    timeZone,
    day: "numeric",
    month: "short",
    year: "numeric",
    hour: "2-digit",
    minute: "2-digit",
  }).format(d);
}

/**
 * Selisih zona (ms) antara waktu lokal di `timeZone` dan UTC pada momen
 * `utcMs` — dihitung lewat Intl agar benar di sekitar DST.
 */
function timezoneOffsetMs(timeZone: string, utcMs: number): number {
  const parts = new Intl.DateTimeFormat("en-US", {
    timeZone,
    hourCycle: "h23",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
    second: "2-digit",
  }).formatToParts(new Date(utcMs));
  const get = (type: string) => Number(parts.find((part) => part.type === type)?.value ?? 0);
  const asUtc = Date.UTC(
    get("year"),
    get("month") - 1,
    get("day"),
    get("hour"),
    get("minute"),
    get("second"),
  );
  return asUtc - utcMs;
}

/**
 * Awal hari lokal (00:00 di `timezone`) untuk tanggal "YYYY-MM-DD",
 * dikembalikan sebagai ISO UTC. Dipakai untuk batas rentang kepatuhan dan
 * volume agar job yang dijadwalkan 21 Nov 00:30 WIB tidak jatuh ke
 * 20 Nov menurut UTC (F-14).
 */
// Bulan berjalan (YYYY-MM) di zona waktu tertentu: bulan default kalender (bukan UTC).
export function currentMonthKey(
  timeZone: string = DEFAULT_TIMEZONE,
  now: Date = new Date(),
): string {
  const p = new Intl.DateTimeFormat("en-GB", {
    timeZone,
    year: "numeric",
    month: "2-digit",
  }).formatToParts(now);
  const y = p.find((x) => x.type === "year")?.value ?? "1970";
  const m = p.find((x) => x.type === "month")?.value ?? "01";
  return y + "-" + m;
}

export function localDayStartUtc(date: string, timezone: string = DEFAULT_TIMEZONE): string {
  const [y, m, d] = date.split("-").map(Number);
  if (!y || !m || !d) return `${date}T00:00:00.000Z`;
  const guess = Date.UTC(y, m - 1, d);
  // Dua iterasi agar offset yang dipakai adalah offset pada hari itu juga
  // (zona ber-DST bisa bergeser di tengah hari).
  const first = guess - timezoneOffsetMs(timezone, guess);
  const second = guess - timezoneOffsetMs(timezone, first);
  return new Date(second).toISOString();
}

/**
 * Rentang tanggal lokal [from, to] (inklusif) sebagai batas UTC
 * [awal hari `from`, awal hari setelah `to`) dalam `timezone`.
 */
export function localDateRangeToUtc(
  from: string,
  to: string,
  timezone: string = DEFAULT_TIMEZONE,
): { fromUtc: string; toUtc: string } {
  const fromUtc = localDayStartUtc(from, timezone);
  const [y, m, d] = to.split("-").map(Number);
  const nextDay = new Date(Date.UTC(y, m - 1, d) + 24 * 60 * 60 * 1000);
  const toDate = `${nextDay.getUTCFullYear()}-${String(nextDay.getUTCMonth() + 1).padStart(2, "0")}-${String(nextDay.getUTCDate()).padStart(2, "0")}`;
  return { fromUtc, toUtc: localDayStartUtc(toDate, timezone) };
}

/** Format tanggal saja (untuk kalender/agenda). */
export function formatDateOnly(
  isoUtc: string,
  timeZone: string = DEFAULT_TIMEZONE,
  locale: string = "id-ID",
): string {
  const d = new Date(isoUtc);
  if (Number.isNaN(d.getTime())) return "tanggal tidak valid";
  return new Intl.DateTimeFormat(locale, {
    timeZone,
    weekday: "long",
    day: "numeric",
    month: "long",
    year: "numeric",
  }).format(d);
}

/** Label zona waktu yang sedang dipakai (ditampilkan di UI bila relevan). */
/**
 * Batch S-3 (S-11): ubah ISO UTC menjadi nilai datetime-local
 * (YYYY-MM-DDTHH:MM) dalam zona waktu yang diminta, bukan zona browser.
 * Dipakai ContentForm agar tenggat awal tampil di zona workspace.
 * Zona tidak valid memakai jam lokal browser (perilaku lama).
 */
export function utcIsoToDatetimeLocalValue(
  isoUtc: string | null | undefined,
  timeZone: string,
): string {
  if (!isoUtc) return "";
  const date = new Date(isoUtc);
  if (Number.isNaN(date.getTime())) return "";
  if (!isValidTimezone(timeZone)) {
    const pad = (n: number) => String(n).padStart(2, "0");
    const y = date.getFullYear();
    const m = pad(date.getMonth() + 1);
    const d = pad(date.getDate());
    const h = pad(date.getHours());
    const mi = pad(date.getMinutes());
    return y + "-" + m + "-" + d + "T" + h + ":" + mi;
  }
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone,
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
    hourCycle: "h23",
  }).formatToParts(date);
  const get = (type: Intl.DateTimeFormatPartTypes) =>
    parts.find((part) => part.type === type)?.value ?? "";
  return (
    get("year") + "-" + get("month") + "-" + get("day") + "T" + get("hour") + ":" + get("minute")
  );
}

export function timezoneLabel(timeZone: string = DEFAULT_TIMEZONE): string {
  return timeZone === "Asia/Jakarta" ? "WIB (Asia/Jakarta)" : timeZone;
}

/** Validasi string zona waktu IANA (tanpa melempar). */
export function isValidTimezone(tz: string): boolean {
  try {
    Intl.DateTimeFormat("id-ID", { timeZone: tz });
    return true;
  } catch {
    return false;
  }
}

/** Umur relatif Bahasa Indonesia dari sebuah timestamp ISO
 * ("baru saja", "3 menit lalu", "2 jam lalu", "5 hari lalu").
 * Di atas 30 hari tampil tanggal saja. */
export function formatAge(isoUtc: string, now: Date = new Date()): string {
  const then = new Date(isoUtc);
  if (Number.isNaN(then.getTime())) return "tanggal tidak valid";
  const diffMs = now.getTime() - then.getTime();
  if (diffMs < 0) return formatDateOnly(isoUtc);
  const minutes = Math.floor(diffMs / 60000);
  if (minutes < 1) return "baru saja";
  if (minutes < 60) return `${minutes} menit lalu`;
  const hours = Math.floor(minutes / 60);
  if (hours < 24) return `${hours} jam lalu`;
  const days = Math.floor(hours / 24);
  if (days < 30) return `${days} hari lalu`;
  return formatDateOnly(isoUtc);
}

/** Sekarang dalam UTC ISO — dipakai untuk stempel client-side saja. */
export function nowUtcIso(): string {
  return new Date().toISOString();
}
