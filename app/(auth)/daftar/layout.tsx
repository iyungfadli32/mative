import type { Metadata } from "next";
import type { ReactNode } from "react";

export const metadata: Metadata = {
  title: "Daftar",
};

export default function DaftarLayout({ children }: { children: ReactNode }) {
  return <>{children}</>;
}
