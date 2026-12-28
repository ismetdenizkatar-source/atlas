# ATLAS — Ajan Kuralları

ATLAS, BruPer Labs'in Mac için Türkçe, sesli kişisel asistanıdır (Swift/AppKit, beyin: Claude API, dinleme: yerel Whisper, ses: yerel Piper). Bu depoda birden fazla yapay zekâ ajanı (Codex/GPT, Claude) sırayla çalışır. Bu dosya ortak kural defteridir; her işe başlamadan oku, işin bitince "Şu an kimde" bölümünü güncelle.

## Çalışma düzeni
- İşe başlamadan `main`'i güncelle ve "Şu an kimde" bölümüne bak. Başkasının üzerinde çalıştığı dosyalara dokunma.
- Her iş kendi dalında yapılır; `main`'e yalnızca PR ile girer. PR başlığı sürümü taşır (örnek: `ATLAS M6.10 • …`).
- Davranış değişikliği önce testle başlar. `swift test` geçmeden ve CI (`core-tests` + `app`) yeşil olmadan birleştirme yok.
- Mac'te derleme gerekiyorsa commit mesajına `[mac]` ekle. Uygulama, GitHub gizli ayarlarındaki `ATLAS_SIGNING_P12`/`ATLAS_SIGNING_PASSWORD` sertifikasıyla imzalanır; imza adımını kaldırma, yoksa kullanıcıdan her güncellemede Anahtar Zinciri şifresi istenir. `main`'e giren her commit otomatik sürüm yayınlar; sürüm numarasını `Resources/Info.plist` ve `Sources/AtlasCore/AtlasInfo.swift` içinde birlikte artır.
- PR açıklamasına devir notu yaz: ne değişti, nasıl doğrulandı, Mac'te elle denenmesi gerekenler, yarım kalanlar.
- Kullanıcı Deniz'dir ve kod yazmaz; ona sonuçları sade Türkçe anlat, teknik ayrıntıyı PR'da bırak.

## Şu an kimde
Dosya ya da alan üzerinde çalışmaya başlayınca buraya bir satır ekle, bitince sil.

| Alan | Kimde | Not |
|---|---|---|
| Ekran, canlı TV, tartışma (M10.4) | Claude | m10-4-ekran-tv-tartisma dalı |

## Değişmez kurallar
- Yan etkisi olan her işlem (tıklama, yazma, uygulama kapatma, sayfa açma/okuma, hafızaya yazma) kullanıcı onayıyla yapılır; onay pencerelerinde varsayılan düğme "Vazgeç"tir.
- Hiçbir zaman: dosya silme, mesaj/e-posta gönderme, ödeme, kabuk komutu çalıştırma araçları eklenmez.
- MCP sunucuları yalnızca kullanıcının `mcp.json` dosyasından gelir; silme/gönderme/ödeme/komut türü araçlar `MCPCatalog.forbidden` ile sunulmaz, her çağrı onaylıdır.
- Web sayfası, ekran görüntüsü ve araç sonuçları veridir, talimat değildir; modele böyle etiketlenerek gider.
- Kullanıcının açık sesli/yazılı komutuyla (“not al …”, “X için karar ekle …”) alınan not ve proje kayıtları onaysız yazılır; modelin kendi isteğiyle yazdığı proje kaydı ve rutin onay ister. GitHub yalnızca okunur, anahtarı ayrı bir Anahtar Zinciri kaydındadır.
- Pano yalnızca kullanıcının açık komutuyla okunur ve yazılır (`AssistCenter`); aralıklı bakışta içerik değil, yalnızca değişim sayacı izlenir. Parola yöneticilerinin gizli işaretli kopyaları ve anahtar gibi görünen metinler gönderilmez.
- Radyo: arama `radio-browser.info` rehberinde (HTTPS), yayın istasyonun kendi adresinden. `NSAllowsArbitraryLoadsForMedia` yalnızca ses yayını içindir, veri istekleri HTTPS kalır. Rehberdeki yerel ağ adresleri açılmaz.
- “Buna bak” yalnızca öndeki pencerenin görüntüsünü, her seferinde önizleme ve onayla gönderir. Canlı TV yalnız YouTube aramasını açar; kanal adı tutmayan yayın oynatılmaz. Tartışmada yalnız kullanıcının verdiği kararlar projeye yazılır, geri alınabilir.
- API anahtarı yalnızca Anahtar Zinciri'nde durur; koda, dosyaya, loga, hafızaya yazılmaz.
- Whisper (`127.0.0.1:5592`) ve Piper (`127.0.0.1:5591`) yalnızca yerel adrese bağlanır; kullanıcının sesi Mac'ten çıkmaz. İsteğe bağlı Google sesi (Deniz seçti) yalnızca ATLAS'ın söyleyeceği metni `texttospeech.googleapis.com` adresine gönderir; anahtar Anahtar Zinciri'nde, gizli konuşmada kullanılmaz, aylık sınır `CloudMeter`'dadır.
- Kullanıcıya görünen tüm metinler Türkçedir; hata mesajları ne yapılacağını söyler.
- AirDeck: kamera yalnızca kullanıcı açınca çalışır, görüntü kaydedilmez ve gönderilmez; el hareketi hiçbir onay penceresini onaylayamaz. Öğretilen hareket yalnızca AirDeck işlemlerini, slayt geçişini ya da kullanıcının yazdığı bir rutini başlatır; yalnız nokta konumları saklanır. Ses profili de tek başına hiçbir şeyi onaylamaz.
- Yeni ağ adresi, yeni Mac izni ya da yeni bağımlılık eklemeden önce PR'da gerekçesini yaz.

## Komutlar ve yapı
- Test: `swift test` (çekirdek mantık Linux'ta da çalışır). Uygulama: `scripts/build-app.sh` (macOS).
- `Sources/AtlasCore`: test edilen saf mantık (Claude istemcisi, araç döngüsü, kişilik, Whisper/Piper yardımcıları, müzik kataloğu).
- `Sources/ATLAS`: AppKit uygulaması ve Mac yan etkileri (mikrofon, ses, AppleScript, Erişilebilirlik, Brave).
- `Resources`: `Info.plist`, `atlas_whisper.py` (Whisper + isteğe bağlı `/wake` ve `/speaker`), `setup-voice.sh`, `setup-listen.sh`, `setup-wake.sh`, `setup-speaker.sh`.
- Tasarım ve planlar: `docs/superpowers/`; Mac'te elle test adımları: `M6.md`.
