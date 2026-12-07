import type { Metadata } from "next";
import type { ReactNode } from "react";

export const metadata: Metadata = {
  title: "Kirim Ulang",
};

export default function KirimUlangLayout({ children }: { children: ReactNode }) {
  return <>{children}</>;
}
