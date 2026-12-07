import type { Metadata } from "next";
import type { ReactNode } from "react";

export const metadata: Metadata = {
  title: "Lupa Password",
};

export default function LupaPasswordLayout({ children }: { children: ReactNode }) {
  return <>{children}</>;
}
