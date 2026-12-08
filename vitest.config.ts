import { defineConfig } from "vitest/config";
import { fileURLToPath } from "node:url";

const rootDir = fileURLToPath(new URL(".", import.meta.url));

export default defineConfig({
  resolve: {
    alias: {
      "@": rootDir,
    },
  },
  test: {
    environment: "node",
    include: ["tests/**/*.test.ts"],
    reporters: ["default"],
    coverage: {
      provider: "v8",
      // (i) R-2: cakupan diukur di setiap `vitest run` (lokal + CI).
      // Ambang awal di bawah hasil ukur 2026-12-09 (statements 61.64,
      // branches 52.93, functions 55.05, lines 63.2) agar CI tetap hijau;
      // naikkan ambang bila cakupan membaik, jangan pernah menurunkannya
      // untuk meloloskan regresi.
      enabled: true,
      reporter: ["text"],
      thresholds: {
        statements: 60,
        branches: 50,
        functions: 50,
        lines: 60,
      },
    },
  },
});
