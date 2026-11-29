// Portföy ürünlerine "features" (JSON dizi) verisini basan tek seferlik script.
import { db } from "../src/lib/db";

const FEATURES: Record<string, string[]> = {
  "gnc-erp": [
    "Müşteri yönetimi (CRM): kişi, firma ve etkileşim geçmişi tek ekranda",
    "Satış fırlatmaları: pipelinedan teklife, tekliften kapamaya uçtan uca takip",
    "Stok ve ürün kataloğu: varyant, barkod ve düşük stok uyarıları",
    "Çok kiracılı mimari: her işletme kendi izole verisinde çalışır",
    "Rol bazlı yetkilendirme ve operasyon logları",
    "Türkçe arayüz, KOBİ ve kafe operasyonlarına göre düzenlenmiş akışlar",
  ],
  randevu: [
    "Müşteri self-servis randevu oluşturma ve iptal",
    "Takvim bazlı müsaitlik yönetimi",
    "E-posta ile hatırlatma ve onay akışı",
    "GNC ERP müşteri havuzuyla entegre çalışma",
    "Sıfır bağımlılık, hafif ve hızlı Bun servis mimarisi",
  ],
  kaloriai: [
    "Yemek fotoğrafından AI Vision ile otomatik kalori tahmini",
    "Makro besin dengesi takibi (protein, karbonhidrat, yağ)",
    "Günlük hedef belirleme ve ilerleme grafikleri",
    "PWA olarak telefona kurulabilen uygulama deneyimi",
    "PostgreSQL üzerinde kişisel beslenme geçmişi",
  ],
  "fruit-storm": [
    "Bağımlılık yapan match-3 bulut oyun mekanikleri",
    "Seviye ilerleme, kombo sistemi ve güç-ups",
    "Canvas 2D üzerinde 60fps akıcı animasyonlar",
    "Liderlik tabloları ve oyuncu istatistikleri",
    "PWA ile çevrimdışı oynanabilirlik",
  ],
  cubiq: [
    "Premium blok yerleştirme bulmacası",
    "Minimalist ve odaklı oynanış tasarımı",
    "El yapımı Canvas render motoru, sıfır framework",
    "Skor ve rekor sistemi, yerel ilerleme kaydı",
    "PWA kurulumu ile uygulama hissi",
  ],
  petguardian: [
    "Evcil hayvan profilleri: aşı, kilo ve veteriner kayıtları",
    "Hatırlatıcılar: aşı, ilaç ve kontrol zamanları",
    "Google Maps üzerinde veteriner ve petshop keşfi",
    "Firebase tabanlı gerçek zamanlı veri senkronizasyonu",
    "Flutter ile hem iOS hem Android tek kod tabanı",
  ],
  "gridpop": [
    "8x8 ızgarada stratejik blok yerleştirme",
    "Satır ve sütun temizleme combosu",
    "Seviyeler arası zorlanan yapay zekâ rakibi",
    "Flutter/Dart ile akıcı 60fps mobil deneyim",
    "Rekor sistemi ve istatistik ekranı",
  ],
};

async function main() {
  for (const [slug, features] of Object.entries(FEATURES)) {
    await db.portfolioProject.update({
      where: { slug },
      data: { features: JSON.stringify(features) },
    });
    console.log(`✓ ${slug}: ${features.length} özellik yazıldı`);
  }
}

main()
  .then(async () => {
    await db.$disconnect();
    console.log("Tamamlandı.");
  })
  .catch(async (e) => {
    console.error(e);
    await db.$disconnect();
    process.exit(1);
  });
