"use client";

import { useEffect, useRef, useState } from "react";
import Link from "next/link";
import { useTheme } from "next-themes";
import { Menu, Moon, Sun, ArrowUpRight, ChevronDown, LayoutGrid } from "lucide-react";
import { Button } from "@/components/ui/button";
import {
  Sheet,
  SheetClose,
  SheetContent,
  SheetHeader,
  SheetTitle,
  SheetTrigger,
} from "@/components/ui/sheet";
import { serviceUrl, SITE } from "@/lib/site-config";
import type { ProjectData } from "./projects";

// Meta.com navigasyon dili: kısa, kategorik, sağa yaslı
const NAV = [
  { href: "#projeler", label: "Projeler" },
  { href: "#sistemler", label: "Sistemler" },
  { href: "#hizmetler", label: "Hizmetler" },
  { href: "#hakkimizda", label: "Şirket" },
  { href: "#sss", label: "S.S.S." },
  { href: "#iletisim", label: "İletişim" },
];

/** Mega-menü grupları — ürünler kategorik kolonlara ayrılır */
const MEGA_GROUPS: { title: string; categories: string[]; desc: string }[] = [
  { title: "Platformlar", categories: ["product"], desc: "Web ve mobil platformlar" },
  { title: "Yapay Zekâ", categories: ["ai"], desc: "AI destekli ürünler" },
  { title: "Oyunlar", categories: ["game"], desc: "Ekosistemin eğlence kanadı" },
];

/**
 * Meta.com tarzı mega-menü — "Ürünler" üzerinde açılan tam genişlik panel;
 * tüm portföy ürünlerine kategorik düzen, canlı rozeti ve tek tıkla erişim.
 */
function ProductsMegaMenu({ projects }: { projects: ProjectData[] }) {
  const [open, setOpen] = useState(false);
  const closeTimer = useRef<ReturnType<typeof setTimeout> | null>(null);

  const enter = () => {
    if (closeTimer.current) clearTimeout(closeTimer.current);
    setOpen(true);
  };
  const leave = () => {
    closeTimer.current = setTimeout(() => setOpen(false), 180);
  };

  // Kurumsal + AI ürünleri: product kategorisinde AI olanları ayır
  const byGroup = MEGA_GROUPS.map((g) => ({
    ...g,
    items: projects.filter((p) => {
      if (g.categories.includes("ai")) return p.slug === "kaloriai";
      if (g.categories.includes("product")) return p.category === "product" && p.slug !== "kaloriai";
      return g.categories.includes(p.category);
    }),
  })).filter((g) => g.items.length > 0);

  return (
    <div className="relative" onMouseEnter={enter} onMouseLeave={leave}>
      <button
        type="button"
        aria-expanded={open}
        aria-haspopup="true"
        onClick={() => setOpen((v) => !v)}
        className="inline-flex items-center gap-1 rounded-full px-3.5 py-2 text-sm text-muted-foreground transition-colors hover:bg-accent hover:text-foreground"
      >
        <LayoutGrid className="size-3.5" />
        Ürünler
        <ChevronDown className={`size-3.5 transition-transform duration-200 ${open ? "rotate-180" : ""}`} />
      </button>

      {open && (
        <div
          role="dialog"
          aria-label="Ürünler mega menüsü"
          className="absolute left-1/2 top-full z-50 mt-2 w-[min(94vw,760px)] -translate-x-1/2 rounded-2xl border border-border bg-popover p-6 shadow-2xl shadow-black/15"
        >
          <div className="grid gap-6 sm:grid-cols-3">
            {byGroup.map((g) => (
              <div key={g.title}>
                <p className="text-xs font-semibold uppercase tracking-[0.16em] text-primary">
                  {g.title}
                </p>
                <p className="mt-0.5 text-xs text-muted-foreground">{g.desc}</p>
                <ul className="mt-3 space-y-1">
                  {g.items.map((p) => (
                    <li key={p.slug}>
                      <a
                        href={
                          p.port != null && p.prodDomain
                            ? serviceUrl({ port: p.port, prodDomain: p.prodDomain })
                            : "#yakinda"
                        }
                        className="group flex items-center justify-between gap-2 rounded-lg px-2.5 py-2 transition-colors hover:bg-accent"
                      >
                        <span className="min-w-0">
                          <span className="flex items-center gap-1.5 text-sm font-medium">
                            {p.name}
                            {p.status === "live" && (
                              <span className="size-1.5 shrink-0 rounded-full bg-primary" aria-hidden="true" />
                            )}
                          </span>
                          <span className="line-clamp-2 block text-xs leading-snug text-muted-foreground">
                            {p.tagline}
                          </span>
                        </span>
                        <ArrowUpRight className="size-3.5 shrink-0 text-muted-foreground opacity-0 transition-opacity group-hover:opacity-100" />
                      </a>
                    </li>
                  ))}
                </ul>
              </div>
            ))}
          </div>

          {/* Alt şerit — tümüne göz at */}
          <div className="mt-5 flex items-center justify-between border-t border-border/70 pt-4">
            <p className="text-xs text-muted-foreground">
              {projects.filter((p) => p.status === "live").length} canlı ürün — hepsi kendi sunucumuzda
            </p>
            <a
              href="#projeler"
              className="meta-link inline-flex items-center gap-1 text-sm text-primary"
              onClick={() => setOpen(false)}
            >
              Tüm portföy
              <ArrowUpRight className="size-3.5" />
            </a>
          </div>
        </div>
      )}
    </div>
  );
}

function Logo() {
  return (
    <Link href="/" className="group flex items-center gap-2.5" aria-label="GNC Inc ana sayfa">
      <span className="relative flex size-9 items-center justify-center rounded-xl bg-primary text-primary-foreground font-bold text-sm tracking-tighter shadow-sm transition-transform group-hover:scale-105">
        gnc
      </span>
      <span className="flex flex-col leading-none">
        <span className="font-semibold text-[15px] tracking-tight">GNC Inc</span>
        <span className="text-[10px] text-muted-foreground tracking-wide">
          YAZILIM & DİJİTAL ÜRÜNLER
        </span>
      </span>
    </Link>
  );
}

function ThemeToggle() {
  const { resolvedTheme, setTheme } = useTheme();
  // Klasik "mounted" deseni: ilk client render'ı SSR ile AYNI olmalı (hydration uyumu).
  // (Bu yüzden setState effect içinde — next-themes'in kanonik yaklaşımı.)
  const [mounted, setMounted] = useState(false);
  // eslint-disable-next-line react-hooks/set-state-in-effect -- mount sonrası tema ikonu senkronizasyonu; alternatifler hydration bozuluyor
  useEffect(() => setMounted(true), []);
  // SSR ile client ilk render'ı birebir aynı olmalı → mounted=false iken koyu varsay
  const dark = mounted && resolvedTheme === "dark";
  return (
    <Button
      variant="ghost"
      size="icon"
      aria-label={dark ? "Açık temaya geç" : "Koyu temaya geç"}
      onClick={() => setTheme(dark ? "light" : "dark")}
      className="text-muted-foreground"
    >
      {mounted ? (
        dark ? (
          <Sun className="size-4.5" />
        ) : (
          <Moon className="size-4.5" />
        )
      ) : (
        <span className="size-4.5" />
      )}
    </Button>
  );
}

export function SiteHeader({ projects }: { projects: ProjectData[] }) {
  // Meta header'ı her zaman katıdır (cam efekti YOK); scroll'da sadece saç-teli gölge eklenir
  const [scrolled, setScrolled] = useState(false);
  const menuButton = useRef<HTMLButtonElement>(null);

  useEffect(() => {
    const onScroll = () => setScrolled(window.scrollY > 8);
    const raf = requestAnimationFrame(onScroll); // ilk durum — async, kurala uygun
    window.addEventListener("scroll", onScroll, { passive: true });
    return () => {
      cancelAnimationFrame(raf);
      window.removeEventListener("scroll", onScroll);
    };
  }, []);

  return (
    <header
      className={`sticky top-0 z-50 border-b border-border bg-background/95 backdrop-blur-sm transition-shadow duration-300 ${
        scrolled ? "shadow-[0_1px_12px_oklch(0.14_0.012_175/8%)]" : ""
      }`}
    >
      <div className="section-x flex h-16 items-center justify-between gap-4">
        <Logo />

        {/* Meta dili: nav ortaya-hizalı, sade metin, hover'da yumuşak zemin */}
        <nav className="hidden md:flex items-center gap-1" aria-label="Ana menü">
          <ProductsMegaMenu projects={projects} />
          {NAV.map((n) => (
            <a
              key={n.href}
              href={n.href}
              className="rounded-full px-3.5 py-2 text-sm text-muted-foreground transition-colors hover:bg-accent hover:text-foreground"
            >
              {n.label}
            </a>
          ))}
        </nav>

        <div className="flex items-center gap-2">
          <ThemeToggle />
          {/* Meta'nın sağdaki küçük yuvarlak aksiyon butonu */}
          <Button
            asChild
            size="sm"
            className="hidden rounded-full px-4 sm:inline-flex"
            variant="default"
          >
            <a href={serviceUrl({ port: 3001, prodDomain: "crm.gncinc.online" })}>
              ERP Girişi
              <ArrowUpRight className="size-3.5" />
            </a>
          </Button>

          <Sheet>
            <SheetTrigger asChild>
              <Button ref={menuButton} variant="ghost" size="icon" className="md:hidden" aria-label="Menüyü aç">
                <Menu className="size-5" />
              </Button>
            </SheetTrigger>
            <SheetContent
              side="right"
              className="w-72 overflow-y-auto"
              onCloseAutoFocus={(e) => {
                // Varsayılan odak dönüşü sayfayı kaydırıp bağlantının hedefini kaçırıyor
                e.preventDefault();
                menuButton.current?.focus({ preventScroll: true });
              }}
            >
              <SheetHeader>
                <SheetTitle className="text-left">GNC Inc</SheetTitle>
              </SheetHeader>
              <nav className="flex flex-col gap-1 px-4" aria-label="Mobil menü">
                {/* Ürünler — mobil mega-menü karşılığı */}
                <p className="px-3 pb-1 pt-2 text-xs font-semibold uppercase tracking-[0.16em] text-primary">
                  Ürünler
                </p>
                {projects.map((p) => (
                  <SheetClose asChild key={p.slug}>
                    <a
                      href={
                        p.port != null && p.prodDomain
                          ? serviceUrl({ port: p.port, prodDomain: p.prodDomain })
                          : "#yakinda"
                      }
                      className="flex items-center justify-between rounded-full px-3 py-2.5 text-sm font-medium text-foreground/90 transition-colors hover:bg-accent"
                    >
                      <span className="flex items-center gap-2">
                        {p.name}
                        {p.status === "live" && (
                          <span className="size-1.5 rounded-full bg-primary" aria-hidden="true" />
                        )}
                      </span>
                      <ArrowUpRight className="size-3.5 text-muted-foreground" />
                    </a>
                  </SheetClose>
                ))}
                <div className="my-2 border-t border-border/70" />
                {NAV.map((n) => (
                  <SheetClose asChild key={n.href}>
                    <a
                      href={n.href}
                      className="rounded-full px-3 py-3 text-base font-medium text-foreground/90 transition-colors hover:bg-accent"
                    >
                      {n.label}
                    </a>
                  </SheetClose>
                ))}
                <a
                  href={serviceUrl({ port: 3001, prodDomain: "crm.gncinc.online" })}
                  className="mt-3 rounded-full bg-primary px-3 py-3 text-center text-sm font-semibold text-primary-foreground"
                >
                  ERP Girişi
                </a>
                <a
                  href={`mailto:${SITE.email}`}
                  className="rounded-full px-3 py-3 text-sm text-muted-foreground"
                >
                  {SITE.email}
                </a>
              </nav>
            </SheetContent>
          </Sheet>
        </div>
      </div>
    </header>
  );
}
