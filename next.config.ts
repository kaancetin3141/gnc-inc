import type { NextConfig } from "next";

const nextConfig: NextConfig = {
  output: "standalone",
  /* config options here */
  typescript: {
    ignoreBuildErrors: true,
  },
  reactStrictMode: false,
  // Prisma client bundle edilmesin — standalone çıktıda sorgu motoru (.node)
  // node_modules içinden çözülür; Next'in izleme ağacına güvenmesek de olur.
  serverExternalPackages: ["@prisma/client"],
};

export default nextConfig;
