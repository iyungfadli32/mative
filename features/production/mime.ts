/**
 * Validasi file aset dari isi file — features/production/mime.ts (Phase 3)
 * Sumber: ADR-0009 §4. Ekstensi nama file TIDAK PERNAH dipercaya: MIME
 * ditentukan dari magic bytes; ukuran dibatasi 10 MB; dimensi dibaca
 * server-side untuk PNG/JPEG/WebP dan video MP4/MOV (durasi + dimensi);
 * PDF tetap tanpa dimensi.
 *
 * Tanpa pemindaian virus di MVP (known limitation) — jangan pernah klaim
 * file aman dari malware.
 */
import { createHash } from "node:crypto";
import { ALLOWED_ASSET_MIME_TYPES, MAX_ASSET_BYTES } from "./constants";

export type DetectedFile = {
  mimeType: (typeof ALLOWED_ASSET_MIME_TYPES)[number];
  width: number | null;
  height: number | null;
  /** Durasi video dalam milidetik; null untuk non-video atau bila tidak terbaca. */
  durationMs: number | null;
  sha256: string;
};

/** Magic bytes per tipe yang diizinkan (ADR-0009 §4). */
const MAGIC: Array<{ mime: (typeof ALLOWED_ASSET_MIME_TYPES)[number]; bytes: number[] }> = [
  { mime: "image/png", bytes: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a] },
  { mime: "image/jpeg", bytes: [0xff, 0xd8, 0xff] },
  { mime: "image/webp", bytes: [0x52, 0x49, 0x46, 0x46] }, // "RIFF" + "WEBP" di offset 8
  { mime: "video/mp4", bytes: [0x66, 0x74, 0x79, 0x70] }, // "ftyp" di offset 4 (brand dicek terpisah)
  { mime: "video/webm", bytes: [0x1a, 0x45, 0xdf, 0xa3] },
  { mime: "application/pdf", bytes: [0x25, 0x50, 0x44, 0x46] }, // "%PDF"
];

/** Brand `ftyp` yang benar-benar MP4 (ISO Base Media). */
const MP4_BRANDS = new Set([
  "isom",
  "iso2",
  "iso3",
  "iso4",
  "iso5",
  "iso6",
  "mp41",
  "mp42",
  "avc1",
  "dash",
  "M4V ",
  "M4P ",
  "M4B ",
  "mmp4",
]);
/** Brand `ftyp` QuickTime (.mov) — wadah berbeda dari MP4 meski sama-sama `ftyp`. */
const QUICKTIME_BRANDS = new Set(["qt  "]);

function matchesMagic(buffer: Buffer, magic: number[], offset = 0): boolean {
  if (buffer.length < offset + magic.length) return false;
  return magic.every((b, i) => buffer[offset + i] === b);
}

/** Cari box `ftyp` di awal file (biasanya offset 4; kadang setelah box `free`/`wide`). */
function findFtypBrand(buffer: Buffer): string | null {
  let offset = 0;
  for (let hop = 0; hop < 5 && offset + 8 <= buffer.length; hop += 1) {
    const size = buffer.readUInt32BE(offset);
    const type = buffer.toString("ascii", offset + 4, offset + 8);
    if (type === "ftyp") {
      if (offset + 12 > buffer.length) return null;
      return buffer.toString("ascii", offset + 8, offset + 12);
    }
    if (size < 8) return null;
    offset += size;
  }
  return null;
}

export function detectMimeType(buffer: Buffer): (typeof ALLOWED_ASSET_MIME_TYPES)[number] | null {
  for (const entry of MAGIC) {
    if (entry.mime === "image/webp") {
      if (
        matchesMagic(buffer, entry.bytes, 0) &&
        matchesMagic(buffer, [0x57, 0x45, 0x42, 0x50], 8)
      ) {
        return "image/webp";
      }
      continue;
    }
    if (entry.mime === "video/mp4") {
      const brand = findFtypBrand(buffer);
      if (brand === null) continue;
      if (QUICKTIME_BRANDS.has(brand)) return "video/quicktime";
      if (MP4_BRANDS.has(brand)) return "video/mp4";
      // Brand `ftyp` lain (mis. "3gp4", "M4A ") bukan MP4/MOV yang diizinkan.
      return null;
    }
    if (matchesMagic(buffer, entry.bytes, 0)) return entry.mime;
  }
  return null;
}

export function sha256Hex(buffer: Buffer): string {
  return createHash("sha256").update(buffer).digest("hex");
}

function readPngDimensions(buffer: Buffer): { width: number; height: number } | null {
  if (buffer.length < 24) return null;
  return { width: buffer.readUInt32BE(16), height: buffer.readUInt32BE(20) };
}

function readJpegDimensions(buffer: Buffer): { width: number; height: number } | null {
  if (buffer.length < 2 || buffer[0] !== 0xff || buffer[1] !== 0xd8) return null;
  let offset = 2;
  while (offset + 9 < buffer.length) {
    if (buffer[offset] !== 0xff) {
      offset += 1;
      continue;
    }
    const marker = buffer[offset + 1];
    if (marker === 0xd8 || marker === 0x01 || (marker >= 0xd0 && marker <= 0xd7)) {
      offset += 2;
      continue;
    }
    if (marker === 0xda) break;
    const segmentLength = buffer.readUInt16BE(offset + 2);
    if (segmentLength < 2 || offset + segmentLength > buffer.length) return null;
    if (
      (marker >= 0xc0 && marker <= 0xc3) ||
      (marker >= 0xc5 && marker <= 0xc7) ||
      (marker >= 0xc9 && marker <= 0xcb) ||
      (marker >= 0xcd && marker <= 0xcf)
    ) {
      return { width: buffer.readUInt16BE(offset + 7), height: buffer.readUInt16BE(offset + 5) };
    }
    offset += segmentLength + 2;
  }
  return null;
}

function readWebpDimensions(buffer: Buffer): { width: number; height: number } | null {
  if (buffer.length < 20) return null;
  const chunk = buffer.toString("ascii", 12, 16);
  if (chunk === "VP8X") {
    if (buffer.length < 30) return null;
    const width = buffer.readUIntLE(24, 3) + 1;
    const height = buffer.readUIntLE(27, 3) + 1;
    return { width, height };
  }
  if (chunk === "VP8L") {
    if (buffer.length < 25) return null;
    const packed = buffer.readUInt32LE(21);
    return { width: (packed & 0x3fff) + 1, height: ((packed >> 14) & 0x3fff) + 1 };
  }
  if (chunk === "VP8 ") {
    if (buffer.length < 30) return null;
    // Frame tag (3 byte) + start code 9d 01 2a, lalu lebar/tinggi 14-bit LE.
    if (buffer[23] !== 0x9d || buffer[24] !== 0x01 || buffer[25] !== 0x2a) return null;
    return { width: buffer.readUInt16LE(26) & 0x3fff, height: buffer.readUInt16LE(28) & 0x3fff };
  }
  return null;
}

export function parseImageDimensions(
  buffer: Buffer,
  mimeType: string,
): { width: number; height: number } | null {
  if (mimeType === "image/png") return readPngDimensions(buffer);
  if (mimeType === "image/jpeg") return readJpegDimensions(buffer);
  if (mimeType === "image/webp") return readWebpDimensions(buffer);
  return null;
}

/**
 * Baca metadata video MP4/MOV (ISO Base Media / QuickTime) tanpa dependensi:
 * durasi dari box `mvhd`, dimensi dari box `tkhd` track video pertama.
 * Mengembalikan null untuk tiap nilai yang tidak ditemukan — bukan error.
 */
export function readVideoMetadata(buffer: Buffer): {
  durationMs: number | null;
  width: number | null;
  height: number | null;
} {
  const none = { durationMs: null, width: null, height: null };
  const moov = findBox(buffer, 0, buffer.length, "moov");
  if (!moov) return none;
  const mvhd = findBox(buffer, moov.start, moov.end, "mvhd");
  let durationMs: number | null = null;
  if (mvhd) {
    const version = buffer[mvhd.start];
    if (version === 0 && mvhd.start + 20 <= mvhd.end) {
      const timescale = buffer.readUInt32BE(mvhd.start + 12);
      const duration = buffer.readUInt32BE(mvhd.start + 16);
      if (timescale > 0) durationMs = Math.round((duration / timescale) * 1000);
    } else if (version === 1 && mvhd.start + 32 <= mvhd.end) {
      const timescale = buffer.readUInt32BE(mvhd.start + 20);
      const duration = Number(buffer.readBigUInt64BE(mvhd.start + 24));
      if (timescale > 0) durationMs = Math.round((duration / timescale) * 1000);
    }
  }
  // Cari track video pertama (hdlr handler_type "vide"), lalu baca tkhd-nya.
  let offset = moov.start;
  while (offset + 8 <= moov.end) {
    const box = readBoxHeader(buffer, offset, moov.end);
    if (!box) break;
    if (box.type === "trak") {
      const mdia = findBox(buffer, box.start, box.end, "mdia");
      const hdlr = mdia ? findBox(buffer, mdia.start, mdia.end, "hdlr") : null;
      const isVideo =
        hdlr &&
        hdlr.start + 12 <= hdlr.end &&
        buffer.toString("ascii", hdlr.start + 8, hdlr.start + 12) === "vide";
      if (isVideo) {
        const tkhd = findBox(buffer, box.start, box.end, "tkhd");
        if (tkhd) {
          const version = buffer[tkhd.start];
          const dimsAt = version === 1 ? tkhd.start + 88 : tkhd.start + 76;
          if (dimsAt + 8 <= tkhd.end) {
            const width = buffer.readUInt32BE(dimsAt) / 65536;
            const height = buffer.readUInt32BE(dimsAt + 4) / 65536;
            if (width > 0 && height > 0) return { durationMs, width, height };
          }
        }
        break;
      }
    }
    offset = box.end;
  }
  return { durationMs, width: null, height: null };
}

function readBoxHeader(
  buffer: Buffer,
  offset: number,
  limit: number,
): { type: string; start: number; end: number } | null {
  if (offset + 8 > limit) return null;
  let size = buffer.readUInt32BE(offset);
  const type = buffer.toString("ascii", offset + 4, offset + 8);
  let headerSize = 8;
  if (size === 1) {
    if (offset + 16 > limit) return null;
    size = Number(buffer.readBigUInt64BE(offset + 8));
    headerSize = 16;
  } else if (size === 0) {
    size = limit - offset;
  }
  if (size < headerSize || offset + size > limit) return null;
  return { type, start: offset + headerSize, end: offset + size };
}

function findBox(
  buffer: Buffer,
  start: number,
  end: number,
  wanted: string,
): { start: number; end: number } | null {
  let offset = start;
  while (offset + 8 <= end) {
    const box = readBoxHeader(buffer, offset, end);
    if (!box) return null;
    if (box.type === wanted) return box;
    offset = box.end;
  }
  return null;
}

/** Ekstensi kanonis per MIME yang diizinkan. */
export function extensionForMime(mimeType: (typeof ALLOWED_ASSET_MIME_TYPES)[number]): string {
  switch (mimeType) {
    case "image/png":
      return "png";
    case "image/jpeg":
      return "jpg";
    case "image/webp":
      return "webp";
    case "video/mp4":
      return "mp4";
    case "video/quicktime":
      return "mov";
    case "video/webm":
      return "webm";
    case "application/pdf":
      return "pdf";
  }
}

/**
 * Selaraskan ekstensi nama file dengan MIME yang terdeteksi dari isi file
 * (R-2 R-4): file PNG bernama `x.mp4` disimpan sebagai `x.png`, file MOV
 * bernama `x.mp4` disimpan sebagai `x.mov`. Nama dasar dipertahankan.
 */
export function alignFilenameExtension(
  fileName: string,
  mimeType: (typeof ALLOWED_ASSET_MIME_TYPES)[number],
): string {
  const ext = extensionForMime(mimeType);
  const dot = fileName.lastIndexOf(".");
  if (dot <= 0) return `${fileName}.${ext}`;
  const current = fileName.slice(dot + 1).toLowerCase();
  if (current === ext) return fileName;
  // "jpeg" dan "jpg" dianggap setara untuk image/jpeg.
  if (mimeType === "image/jpeg" && current === "jpeg") return fileName;
  return `${fileName.slice(0, dot)}.${ext}`;
}

export function validateAssetFile(
  buffer: Buffer,
): { ok: true; detected: DetectedFile } | { ok: false; error: string } {
  if (buffer.length > MAX_ASSET_BYTES) {
    return { ok: false, error: `File melebihi batas ${MAX_ASSET_BYTES / 1024 / 1024} MB.` };
  }
  const mimeType = detectMimeType(buffer);
  if (!mimeType) {
    return {
      ok: false,
      error:
        "Jenis file tidak diizinkan. Yang diterima: PNG, JPEG, WebP, MP4, MOV, WebM, PDF (dicek dari isi file).",
    };
  }
  const dimensions = parseImageDimensions(buffer, mimeType);
  const video =
    mimeType === "video/mp4" || mimeType === "video/quicktime" ? readVideoMetadata(buffer) : null;
  const width = dimensions?.width ?? video?.width ?? null;
  const height = dimensions?.height ?? video?.height ?? null;
  return {
    ok: true,
    detected: {
      mimeType,
      width,
      height,
      durationMs: video?.durationMs ?? null,
      sha256: sha256Hex(buffer),
    },
  };
}

export function sanitizeFileName(name: string): string {
  const base = name
    .normalize("NFKD")
    .replace(/[\u0300-\u036f]/g, "")
    .replace(/[^a-zA-Z0-9._-]/g, "-")
    .replace(/-+/g, "-")
    .replace(/-+(\.|$)/g, "$1")
    .replace(/^[-.]+|[-.]+$/g, "")
    .slice(0, 100);
  return base || "file";
}
