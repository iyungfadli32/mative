import type { Metadata } from "next";
import type { ReactNode } from "react";

export const metadata: Metadata = {
  title: "Masuk",
};

export default function MasukLayout({ children }: { children: ReactNode }) {
  return <>{children}</>;
}
