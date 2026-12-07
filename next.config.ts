import type { NextConfig } from "next";

const nextConfig: NextConfig = {
  // Supabase belum dikonfigurasi saat build awal: halaman yang memakai
  // Supabase harus lazy/opsional agar production build lolos tanpa kredensial.
  // Lihat lib/supabase/* dan docs/decisions/ADR-0004-auth-supabase.md.

  // Header keamanan (S-11/S-6). HSTS SENGAJA tidak ditambahkan di sini:
  // Vercel sudah mengirim strict-transport-security di semua respons.
  // CSP juga dilewati — skrip/style inline aplikasi butuh rollout hati-hati.
  async headers() {
    return [
      {
        source: "/:path*",
        headers: [
          { key: "X-Content-Type-Options", value: "nosniff" },
          {
            key: "Referrer-Policy",
            value: "strict-origin-when-cross-origin",
          },
          { key: "X-Frame-Options", value: "SAMEORIGIN" },
          {
            key: "Permissions-Policy",
            value: "camera=(), microphone=(), geolocation=()",
          },
        ],
      },
    ];
  },

  // Optimasi impor paket drag-and-drop (S-11/S-6): hanya modul yang dipakai
  // yang masuk bundle, bukan seluruh paket @dnd-kit.
  experimental: {
    optimizePackageImports: ["@dnd-kit/core", "@dnd-kit/sortable", "@dnd-kit/utilities"],
  },
};

export default nextConfig;
