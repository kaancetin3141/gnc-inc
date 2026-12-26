// GridPop landing — :3007 (Flutter oyununun web vitrini)
import { serveLanding } from "./landing";

serveLanding({
  port: 3007,
  name: "GridPop",
  tagline: "Özgün mekanikli blok yerleştirme bulmacası — klasik, zamana karşı ve günlük görev modları.",
  kind: "Oyun",
  platforms: ["Android", "iOS"],
  desc: [
    "GridPop, alıştığınız blok bulmacalara özgün mekanikler katar: her hamleniz ekonomiyi besler, biriktirdiğiniz coinler yeni temalar açar.",
    "Flutter ile geliştirildi; akıcı animasyonlar ve günlük görev döngüsüyle her gün geri dönmeniz için tasarlandı.",
  ],
  features: [
    { title: "4 oyun modu", desc: "Klasik, zamana karşı, zen ve günlük görev — her modda ayrı rekor tablosu." },
    { title: "Coin ekonomisi", desc: "Kazandığın coinlerle tema ve güçlendirici aç." },
    { title: "Başarımlar", desc: "22 başarım; oyna, ilerlemeni takip et, koleksiyonunu tamamla." },
    { title: "Çevrimdışı oynanır", desc: "İnternet gerekmez; ilerlemen cihazında saklanır." },
  ],
  screenshots: [
    { file: "gridpop-home.webp", alt: "GridPop ana menü: en iyi skor, seri ve coinler" },
    { file: "gridpop-game.webp", alt: "GridPop klasik oyun: tahta, parçalar ve güçlendiriciler" },
    { file: "gridpop-daily.webp", alt: "GridPop günlük görev ve yedi günlük seri" },
  ],
  privacy: [
    "Son güncelleme: 26 Aralık 2026",
    "GridPop hesap istemez ve kişisel veri toplamaz. Android ve iOS uygulaması internete bağlanmaz.",
    "Skorların, ayarların, coinlerin ve başarımların yalnız kendi cihazında saklanır. Ayarlar içindeki “Tüm ilerlemeyi sıfırla” seçeneğiyle veya uygulamayı kaldırarak silebilirsin.",
    "Uygulamada reklam, izleme veya üçüncü taraf analiz aracı yoktur. Bu değişirse önce bu sayfa güncellenir.",
    'Soruların için: <a href="mailto:info@gncinc.online">info@gncinc.online</a>',
  ],
  accent: "oklch(0.75 0.12 150)",
});
