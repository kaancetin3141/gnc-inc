"use client";

import { useMemo } from "react";
import { ArrowUpRight, Check } from "lucide-react";
import { Dialog, DialogContent, DialogTitle, DialogHeader } from "@/components/ui/dialog";
import { Badge } from "@/components/ui/badge";
import { serviceUrl } from "@/lib/site-config";
import type { ProjectData } from "./projects";

const CATEGORY_LABEL: Record<string, string> = {
  product: "Ürün",
  game: "Oyun",
  platform: "Platform",
};

/**
 * Portföy ürün detayı — tek sayfa kısıtı nedeniyle ayrı rota YOK;
 * tüm zengin içerik (özellikler, tech, canlı erişim) bu diyaloğda sunulur.
 */
export function ProductModal({
  project,
  open,
  onOpenChange,
}: {
  project: ProjectData | null;
  open: boolean;
  onOpenChange: (open: boolean) => void;
}) {
  const features = useMemo<string[]>(() => {
    if (!project?.features) return [];
    try {
      const parsed = JSON.parse(project.features);
      return Array.isArray(parsed) ? parsed.filter((f) => typeof f === "string") : [];
    } catch {
      return [];
    }
  }, [project]);

  const techs = (project?.techStack ?? "")
    .split(",")
    .map((t) => t.trim())
    .filter(Boolean);

  const href =
    project && project.port != null && project.prodDomain
      ? serviceUrl({ port: project.port, prodDomain: project.prodDomain })
      : null;

  if (!project) return null;

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="max-w-2xl gap-0 overflow-hidden p-0">
        <DialogHeader className="sr-only">
          <DialogTitle>{project.name} — ürün detayları</DialogTitle>
        </DialogHeader>

        {/* Görsel başlık */}
        <div className="relative aspect-[16/8] w-full overflow-hidden bg-secondary">
          {project.image ? (
            <img
              src={project.image}
              alt={`${project.name} arayüzü`}
              className="size-full object-cover"
            />
          ) : (
            <div className="grid-pattern size-full" />
          )}
          <div className="absolute inset-0 bg-gradient-to-t from-black/55 via-transparent to-transparent" />
          <div className="absolute bottom-4 left-5 right-5 flex flex-wrap items-end justify-between gap-3">
            <div>
              <div className="flex flex-wrap items-center gap-2">
                <Badge variant="secondary" className="glass text-[10px]">
                  {CATEGORY_LABEL[project.category] ?? project.category}
                </Badge>
                {project.status === "live" && (
                  <Badge className="glass gap-1 border-primary/40 bg-primary/20 text-[10px] text-primary">
                    <span className="size-1.5 rounded-full bg-primary" />
                    Canlı
                  </Badge>
                )}
              </div>
              <h2 className="mt-2 text-2xl font-bold tracking-tight text-white">
                {project.name}
              </h2>
              <p className="text-sm font-medium text-primary">{project.tagline}</p>
            </div>
            {project.port != null && (
              <Badge
                variant="secondary"
                className="bg-black/40 font-mono text-[10px] text-white/80"
              >
                :{project.port}
              </Badge>
            )}
          </div>
        </div>

        {/* İçerik — kaydırılabilir gövde */}
        <div className="max-h-[55svh] overflow-y-auto">
          <div className="space-y-6 p-6">
            <p className="text-pretty leading-relaxed text-muted-foreground">
              {project.description}
            </p>

            {features.length > 0 && (
              <section aria-label={`${project.name} özellikleri`}>
                <h3 className="text-xs font-semibold uppercase tracking-[0.18em] text-primary">
                  Öne çıkanlar
                </h3>
                <ul className="mt-3 grid gap-2.5 sm:grid-cols-2">
                  {features.map((f) => (
                    <li key={f} className="flex items-start gap-2.5 text-sm leading-snug">
                      <span className="mt-0.5 flex size-4 shrink-0 items-center justify-center rounded-full bg-primary/15">
                        <Check className="size-2.5 text-primary" />
                      </span>
                      <span>{f}</span>
                    </li>
                  ))}
                </ul>
              </section>
            )}

            {techs.length > 0 && (
              <section aria-label="Teknolojiler">
                <h3 className="text-xs font-semibold uppercase tracking-[0.18em] text-primary">
                  Teknolojiler
                </h3>
                <div className="mt-3 flex flex-wrap gap-2">
                  {techs.map((t) => (
                    <span
                      key={t}
                      className="rounded-full border border-border/70 bg-muted/50 px-3 py-1 font-mono text-xs text-muted-foreground"
                    >
                      {t}
                    </span>
                  ))}
                </div>
              </section>
            )}

            {/* Canlı erişim CTA'sı */}
            <div className="flex flex-wrap items-center justify-between gap-3 rounded-2xl border border-border/70 bg-muted/40 p-4">
              <div>
                <p className="text-sm font-semibold tracking-tight">
                  {project.status === "live" ? "Şu an canlı" : "Yakında"}
                </p>
                <p className="text-xs text-muted-foreground">
                  {project.prodDomain ?? "Üretim adresi yakında açıklanacak"}
                </p>
              </div>
              {href && (
                <a href={href} className="pill pill-solid px-5 py-2.5 text-sm">
                  Ürünü Aç
                  <ArrowUpRight className="size-4" />
                </a>
              )}
            </div>
          </div>
        </div>
      </DialogContent>
    </Dialog>
  );
}
