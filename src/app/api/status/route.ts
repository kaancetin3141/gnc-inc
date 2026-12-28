import { NextResponse } from "next/server";
import { SERVICES } from "@/lib/site-config";

export const dynamic = "force-dynamic";

// 15 sn sunucu-taraflı cache — sayfa her açılışta servis başına istek atmasın
type StatusEntry = {
  id: string;
  name: string;
  port: number;
  desc: string;
  prodDomain: string;
  ok: boolean;
  ms: number | null;
};
type CacheShape = { at: number; data: StatusEntry[] };
let cache: CacheShape | null = null;
const TTL = 15_000;

async function checkOne(port: number, healthPath: string): Promise<{ ok: boolean; ms: number | null }> {
  const ctrl = new AbortController();
  const t = setTimeout(() => ctrl.abort(), 1600);
  const start = Date.now();
  try {
    // Hafif health ucu — Next dev servislerde ana sayfa derlemesini (RAM şişmesi) tetiklemez
    const res = await fetch(`http://127.0.0.1:${port}${healthPath}`, {
      signal: ctrl.signal,
      cache: "no-store",
      headers: { "user-agent": "gnc-inc/status/1.0" },
    });
    clearTimeout(t);
    return { ok: res.ok, ms: Date.now() - start };
  } catch {
    clearTimeout(t);
    return { ok: false, ms: null };
  }
}

// GET /api/status — canlı sistemlerin sağlık kontrolü
export async function GET() {
  const now = Date.now();
  if (cache && now - cache.at < TTL) {
    return NextResponse.json({ ok: true, at: cache.at, cached: true, items: cache.data });
  }
  const results = await Promise.all(
    SERVICES.map(async (s): Promise<StatusEntry> => {
      let r = await checkOne(s.healthPort ?? s.port, s.healthPath);
      // Köprüsüz kurulum: servisin kendi portuna bak
      if (!r.ok && s.healthPort) r = await checkOne(s.port, s.healthPath);
      return {
        id: s.id,
        name: s.name,
        port: s.port,
        desc: s.desc,
        prodDomain: s.prodDomain,
        ok: r.ok,
        ms: r.ms,
      };
    }),
  );
  cache = { at: now, data: results };
  return NextResponse.json({ ok: true, at: now, cached: false, items: results });
}
