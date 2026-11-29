"use client";

import { useState, type ReactNode } from "react";
import { Dialog, DialogContent, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { ScrollArea } from "@/components/ui/scroll-area";
import { SITE } from "@/lib/site-config";

/**
 * Yasal metin görüntüleyici — tek sayfa kısıtı nedeniyle ayrı route YOK;
 * Meta.com alt-bar ritmiyle inline diyaloglar üzerinden açılır.
 */
function LegalDialog({
  label,
  title,
  children,
}: {
  label: string;
  title: string;
  children: ReactNode;
}) {
  const [open, setOpen] = useState(false);
  return (
    <Dialog open={open} onOpenChange={setOpen}>
      <button
        type="button"
        onClick={() => setOpen(true)}
        className="underline-offset-4 transition-colors hover:text-foreground hover:underline"
      >
        {label}
      </button>
      <DialogContent className="max-w-lg">
        <DialogHeader>
          <DialogTitle className="pr-6 text-left">{title}</DialogTitle>
        </DialogHeader>
        <ScrollArea className="max-h-96 pr-3">
          <div className="space-y-3 text-sm leading-relaxed text-muted-foreground">
            {children}
          </div>
        </ScrollArea>
      </DialogContent>
    </Dialog>
  );
}

const KVKK_BODY = (
  <>
    <p>
      <strong className="text-foreground">Veri Sorumlusu:</strong> {SITE.legal},{" "}
      {SITE.domain} — {SITE.email}
    </p>
    <p>
      KVKK (6698 sayılı Kanun) kapsamında kişisel verileriniz; iletişim formu ve bülten
      kaydı sırasında yalnızca <strong className="text-foreground">ad-soyad, e-posta ve
      mesaj içeriği</strong> olarak, talebinizi yanıtlamak ve tarafımıza ulaştırmak
      amacıyla işlenir.
    </p>
    <p>
      Verileriniz üçüncü taraflarla paylaşılmaz, yurt dışına aktarılmaz ve reklam
      amacıyla kullanılmaz. Bülten kayıtları, gönderdiğimiz her e-postadaki tek tıkla
      ayrılma bağlantısıyla dilediğiniz anca silinir.
    </p>
    <p>
      6698 sayılı Kanun&rsquo;un 11. maddesi uyarınca verilerinize erişme, düzeltme,
      silme ve işlemeye itiraz etme haklarınız için {SITE.email} adresine
      başvurabilirsiniz. Başvurular en geç 30 gün içinde yanıtlanır.
    </p>
  </>
);

const PRIVACY_BODY = (
  <>
    <p>
      Bu site üzerinden paylaştığınız tüm bilgiler, {SITE.legal} tarafından yalnızca
      size hizmet verebilmek amacıyla saklanır. İletişim formlarından gelen mesajlar
      ve bülten kayıtları, güvenli kendi sunucumuzda PostgreSQL veritabanlarında
      tutulur.
    </p>
    <p>
      Sitede reklam veya üçüncü taraf izleyici (tracking) çerezi kullanılmaz. Yalnızca
      tema tercihiniz tarayıcınızda saklanır; bu bilgi hiçbir sunucuya gönderilmez.
    </p>
    <p>
      Canlı sistem durumu bölümü, hizmetlerimizin ulaşılabilirliğini göstermek için
      sistemsel sağlık kontrolleri yapar; bu kontroller hiçbir kişisel veri
      toplamaz.
    </p>
  </>
);

const COOKIE_BODY = (
  <>
    <p>
      {SITE.domain} çatısı altındaki sitelerde temel işleyiş için zorunlu, çerez
      benzeri yalnızca <strong className="text-foreground">tema tercihi</strong> localStorage
      öğesi kullanılır.
    </p>
    <p>
      Reklam, pazarlama veya profil oluşturma amaçlı çerez <strong className="text-foreground">
      kullanılmamaktadır</strong>. Bu nedenle çerez onay bandı gösterilmez.
    </p>
    <p>
      Tarayıcı ayarlarınızdan localStorage öğelerini dilediğiniz an temizleyebilirsiniz;
      bu, sitenin çalışmasını etkilemez.
    </p>
  </>
);

/** Alt bardaki yasal link dizisi — © satırının sağında Meta tarzı ince bağlantılar */
export function LegalLinks() {
  return (
    <div className="flex flex-wrap items-center gap-x-4 gap-y-1.5">
      <LegalDialog label="KVKK Aydınlatma Metni" title="KVKK Aydınlatma Metni">
        {KVKK_BODY}
      </LegalDialog>
      <LegalDialog label="Gizlilik Politikası" title="Gizlilik Politikası">
        {PRIVACY_BODY}
      </LegalDialog>
      <LegalDialog label="Çerez Politikası" title="Çerez Politikası">
        {COOKIE_BODY}
      </LegalDialog>
    </div>
  );
}
