/**
 * Unit test deteksi MIME + metadata aset — tests/mime.test.ts (Batch R-2)
 * Murni (tanpa DB): brand ftyp MP4 vs MOV, selarasan ekstensi nama file,
 * dimensi WebP, metadata video (durasi + dimensi) dari struktur box sintetis.
 */
import { describe, expect, it } from "vitest";
import {
  alignFilenameExtension,
  detectMimeType,
  extensionForMime,
  parseImageDimensions,
  readVideoMetadata,
  validateAssetFile,
} from "@/features/production/mime";

/** Box ISO Base Media (MP4/MOV): size big-endian + type + payload. */
function box(type: string, payload: Buffer): Buffer {
  const out = Buffer.alloc(8 + payload.length);
  out.writeUInt32BE(8 + payload.length, 0);
  out.write(type, 4, "ascii");
  payload.copy(out, 8);
  return out;
}

function ftypBuffer(brand: string): Buffer {
  return box(
    "ftyp",
    Buffer.concat([Buffer.from(brand, "ascii"), Buffer.alloc(4), Buffer.from(brand, "ascii")]),
  );
}

/** mvhd versi 0: timescale + durasi (payload 100 byte). */
function mvhdBox(timescale: number, duration: number): Buffer {
  const payload = Buffer.alloc(100);
  payload.writeUInt32BE(timescale, 12);
  payload.writeUInt32BE(duration, 16);
  payload.writeUInt32BE(0x00010000, 20);
  payload.writeUInt16BE(0x0100, 24);
  return box("mvhd", payload);
}

/** tkhd versi 0: lebar/tinggi 16.16 fixed point di offset payload 76/80. */
function tkhdBox(width: number, height: number): Buffer {
  const payload = Buffer.alloc(84);
  payload.writeUInt32BE(1, 12);
  payload.writeUInt32BE(5000, 20);
  payload.writeUInt32BE(width << 16, 76);
  payload.writeUInt32BE(height << 16, 80);
  return box("tkhd", payload);
}

function hdlrBox(): Buffer {
  const payload = Buffer.alloc(25);
  payload.write("vide", 8, "ascii");
  return box("hdlr", payload);
}

/** MP4/MOV sintetis: ftyp + moov(mvhd + trak(tkhd + mdia/hdlr vide)). */
function videoBuffer(brand: string): Buffer {
  const mdia = box("mdia", hdlrBox());
  const trak = box("trak", Buffer.concat([tkhdBox(640, 360), mdia]));
  const moov = box("moov", Buffer.concat([mvhdBox(1000, 5000), trak]));
  return Buffer.concat([ftypBuffer(brand), moov]);
}

/** WebP VP8X sintetis (chunk size little-endian). */
function webpBuffer(width: number, height: number): Buffer {
  const payload = Buffer.alloc(10);
  payload.writeUIntLE(width - 1, 4, 3);
  payload.writeUIntLE(height - 1, 7, 3);
  const vp8x = Buffer.alloc(8 + 10);
  vp8x.write("VP8X", 0, "ascii");
  vp8x.writeUInt32LE(10, 4);
  payload.copy(vp8x, 8);
  const out = Buffer.alloc(12 + vp8x.length);
  out.write("RIFF", 0, "ascii");
  out.writeUInt32LE(4 + vp8x.length, 4);
  out.write("WEBP", 8, "ascii");
  vp8x.copy(out, 12);
  return out;
}

/** PNG minimal (signature + IHDR). */
function pngBuffer(width: number, height: number): Buffer {
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(width, 0);
  ihdr.writeUInt32BE(height, 4);
  ihdr[8] = 8;
  ihdr[9] = 2;
  const chunk = Buffer.alloc(12 + 13);
  chunk.writeUInt32BE(13, 0);
  chunk.write("IHDR", 4, "ascii");
  ihdr.copy(chunk, 8);
  const sig = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
  return Buffer.concat([sig, chunk]);
}

describe("detectMimeType — brand ftyp (R-4)", () => {
  it("MP4 brand isom -> video/mp4", () => {
    expect(detectMimeType(videoBuffer("isom"))).toBe("video/mp4");
  });

  it("MP4 brand mp42 -> video/mp4", () => {
    expect(detectMimeType(videoBuffer("mp42"))).toBe("video/mp4");
  });

  it("MOV brand qt (spasi) -> video/quicktime, bukan video/mp4", () => {
    expect(detectMimeType(videoBuffer("qt  "))).toBe("video/quicktime");
  });

  it("brand ftyp lain (3gp4) -> null (ditolak)", () => {
    expect(detectMimeType(videoBuffer("3gp4"))).toBeNull();
  });

  it("PNG -> image/png", () => {
    expect(detectMimeType(pngBuffer(800, 600))).toBe("image/png");
  });

  it("WebP (RIFF/WEBP) -> image/webp", () => {
    expect(detectMimeType(webpBuffer(800, 600))).toBe("image/webp");
  });
});

describe("alignFilenameExtension (R-4)", () => {
  it("PNG bernama .mp4 -> .png", () => {
    expect(alignFilenameExtension("foto.mp4", "image/png")).toBe("foto.png");
  });

  it("MOV bernama .mp4 -> .mov", () => {
    expect(alignFilenameExtension("klip.mp4", "video/quicktime")).toBe("klip.mov");
  });

  it("MP4 bernama .mov -> .mp4", () => {
    expect(alignFilenameExtension("klip.mov", "video/mp4")).toBe("klip.mp4");
  });

  it("JPEG .jpeg tetap .jpeg (jpeg/jpg setara)", () => {
    expect(alignFilenameExtension("foto.jpeg", "image/jpeg")).toBe("foto.jpeg");
  });

  it("ekstensi sudah cocok tidak berubah", () => {
    expect(alignFilenameExtension("foto.png", "image/png")).toBe("foto.png");
    expect(alignFilenameExtension("klip.mov", "video/quicktime")).toBe("klip.mov");
  });
});

describe("extensionForMime (R-4)", () => {
  it("video/quicktime -> mov", () => {
    expect(extensionForMime("video/quicktime")).toBe("mov");
  });

  it("video/mp4 -> mp4", () => {
    expect(extensionForMime("video/mp4")).toBe("mp4");
  });
});

describe("parseImageDimensions — WebP (R-10)", () => {
  it("VP8X 800x600 terbaca", () => {
    expect(parseImageDimensions(webpBuffer(800, 600), "image/webp")).toEqual({
      width: 800,
      height: 600,
    });
  });

  it("PNG 800x600 terbaca", () => {
    expect(parseImageDimensions(pngBuffer(800, 600), "image/png")).toEqual({
      width: 800,
      height: 600,
    });
  });
});

describe("readVideoMetadata (R-10)", () => {
  it("MP4: durasi 5000 ms + 640x360 dari mvhd/tkhd", () => {
    expect(readVideoMetadata(videoBuffer("isom"))).toEqual({
      durationMs: 5000,
      width: 640,
      height: 360,
    });
  });

  it("MOV: durasi 5000 ms + 640x360 dari mvhd/tkhd", () => {
    expect(readVideoMetadata(videoBuffer("qt  "))).toEqual({
      durationMs: 5000,
      width: 640,
      height: 360,
    });
  });

  it("tanpa moov -> semua null", () => {
    expect(readVideoMetadata(ftypBuffer("isom"))).toEqual({
      durationMs: null,
      width: null,
      height: null,
    });
  });
});

describe("validateAssetFile — MOV (R-4/R-10)", () => {
  it("MOV valid: ok + mime quicktime + durasi + dimensi", () => {
    const result = validateAssetFile(videoBuffer("qt  "));
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    expect(result.detected.mimeType).toBe("video/quicktime");
    expect(result.detected.durationMs).toBe(5000);
    expect(result.detected.width).toBe(640);
    expect(result.detected.height).toBe(360);
  });

  it("MP4 valid: ok + mime mp4 + durasi + dimensi", () => {
    const result = validateAssetFile(videoBuffer("isom"));
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    expect(result.detected.mimeType).toBe("video/mp4");
    expect(result.detected.durationMs).toBe(5000);
    expect(result.detected.width).toBe(640);
    expect(result.detected.height).toBe(360);
  });
});
