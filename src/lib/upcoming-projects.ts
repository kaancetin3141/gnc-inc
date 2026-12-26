import type { ProjectData } from "@/components/site/projects";

/**
 * Henüz yayında olmayan projeler. Otomatik dağıtım seed çalıştırmadığı için
 * veritabanında değil kodda durur. Proje yayına girince prisma/seed.ts'e
 * port + prodDomain ile eklenir; aynı slug veritabanında varsa o kayıt geçerlidir.
 */
export const UPCOMING_PROJECTS: ProjectData[] = [
  {
    slug: "cizer",
    name: "Çizer",
    tagline: "Mimarlar için 2B ve 3B çizim",
    description:
      "Mimarlar, iç mimarlar ve mimarlık öğrencileri için Türkçe çizim ve modelleme uygulaması. Planı 2B çizin, aynı çizimden duvar, döşeme ve çatıyla 3B modele geçin. Tek kod tabanından web, masaüstü ve mobil için geliştiriliyor.",
    category: "product",
    port: null,
    prodDomain: null,
    techStack: "TypeScript, React, Three.js, Vite, Tauri, Capacitor",
    features: JSON.stringify([
      "Çizgi, çoklu çizgi, daire, yay, metin ve ölçü araçları",
      "Uç, orta, merkez ve kesişim noktalarına yakalama",
      "2B plandan duvar, döşeme ve çatı oluşturma",
      "Katmanlar, mm/cm/m birimleri ve ölçek desteği",
      "DXF içe aktarma; PDF, SVG, PNG, DXF, OBJ ve glTF dışa aktarma",
      "Komut satırı ve klavye kısayollarıyla çizim",
    ]),
    image: "/images/proj-cizer.jpg",
    status: "soon",
    featured: false,
  },
  {
    slug: "ikimiz",
    name: "İkimiz",
    tagline: "İkinizin ortak alanı",
    description:
      "Çiftler için ortak bir uygulama: yapılacaklar, önemli günler, anı defteri, sohbet ve birlikte oynanan oyunlar tek yerde. Davet koduyla eşleşin, her şeyi iki kişi birlikte kullanın.",
    category: "product",
    port: null,
    prodDomain: null,
    techStack: "Next.js 16, TypeScript, Prisma, SQLite, Tailwind CSS",
    features: JSON.stringify([
      "Davet koduyla iki kişilik ortak alan",
      "Yıldönümü ve önemli günler için geri sayım",
      "Birlikte oynanan 30 çift oyunu",
      "Kazı kazan kartlarıyla buluşma önerileri",
      "Anı defteri, sevgi notları ve sohbet",
      "İsteğe bağlı konum paylaşımı",
    ]),
    image: "/images/proj-ikimiz.jpg",
    status: "soon",
    featured: false,
  },
  {
    slug: "usta-berber",
    name: "Usta Berber",
    tagline: "Berber salonu yönetim sistemi",
    description:
      "Berber salonları için online randevu ve işletme yönetimi. Müşteri hizmeti, berberi ve saati seçer; salon sahibi randevuları, çalışanları, müşterileri ve yorumları tek panelden yönetir.",
    category: "product",
    port: null,
    prodDomain: null,
    techStack: "Next.js 16, TypeScript, Prisma, SQLite, Tailwind CSS, PWA",
    features: JSON.stringify([
      "4 adımda online randevu: hizmet, berber, saat, onay",
      "Çalışma programı ve izin günlerine göre müsait saatler",
      "Aynı saate çift randevuyu engelleme",
      "Müşteri geçmişi ve çalışan notları",
      "Salon sahibi, berber ve müşteri için ayrı yetkiler",
      "Portföy galerisi, puan ve yorum yönetimi",
    ]),
    image: "/images/proj-usta-berber.jpg",
    status: "soon",
    featured: false,
  },
];
