# ATLAS 2.0 — Tasarım Dokümanı

Tarih: 2026-12-18 · Durum: onay bekliyor · Sahibi: BruPer Labs

## 1. Amaç ve neden

ATLAS, kullanıcının MacBook'unda yaşayan, Jarvis tarzı kişisel bir sesli asistan. Kullanıcı "Atlas" diye seslenir ya da bir kısayola basar, Türkçe konuşur. ATLAS Türkçe bir erkek sesiyle cevap verir ve Mac'te iş yapar: uygulama açar, müziği yönetir, hatırlatma kurar, not tutar, dosya bulur, web'de arar.

ChatGPT ile yapılan ATLAS 1.0.1 çalışan bir başlangıç. Ancak 1.0.1'in kalbi, modelin iş yapmasına bilerek izin vermiyor: komutlar sabit bir listeden eşleşiyor. Ayrıca kullanıcıyı uzun vadede tanımıyor, uzun süre dinlemiyor ve hata mesajları kullanıcıyı yoruyor. 2.0'ın amacı "ne istediğimi anla, gereken adımları kendin seç" mantığıyla çalışan bir asistan. 1.0.1'de çözülmüş Mac işleri (konuşma tanıma, izinler, Anahtar Zinciri) ise yeniden kullanılıyor.

## 2. Hedefler

- Sesle karşılıklı konuşma: "Atlas" diye çağırma ya da kısayol, ardından karşılıklı sohbet. "Tamam, teşekkürler" ile uykuya dönüş.
- Beyin Claude API. Günlük işler Haiku 5.5'te, zor işler Sonnet 5.5'te.
- Türkçe erkek sesi. İlk ses motoru Piper (yerel, ücretsiz). Ses motoru takılıp çıkarılabilir olacak: Azure'a geçmek tek bir ayar.
- Araç kullanan beyin: model bir araç kutusundan gerekeni seçer, birden fazla adımı tek komutta yapar.
- Kalıcı hafıza: kullanıcının "bunu hatırla" dediği şeyler uygulama kapansa da kalır ve her konuşmada kullanılır.
- "Günaydın" özeti: günün ilk açılışında hatırlatmaları ve notları kısaca söyler.
- Düz Türkçe, yol gösteren hata mesajları.
- Masrafı görünür kılmak: ayarlarda bu ayki tahmini harcama gösterilir.

## 3. Hedef dışı (bu sürümde yok)

- Telefon kumandası (2. Aşama) ve bruperlabs.com asistanı (3. Aşama).
- E-posta ya da takvim okuma, mesaj gönderme.
- Dosya silme, terminal komutu çalıştırma ya da geri alınamayan herhangi bir işlem.
- Tamamen yerel ve sürekli açık uyanma sözü (bkz. 7.2. Ölçüp sonraki sürümde karar verilecek).
- Yerel yapay zekâ modeli. App Store ya da Apple noter onayı.

## 4. Başarısız sayılma koşulları (çalışsa bile)

- Sürpriz fatura. Kullanıcı ne harcadığını göremiyorsa başarısızdır.
- ATLAS'ın istenmeyen bir şey yapması.
- Sesli cevapların uzun ve robotik monologlara dönüşmesi. Varsayılan cevap 1-3 cümle olur.
- Kullanıcının anlamadığı teknik hata kodları.

## 5. Kısıtlar

- Donanım: MacBook Air M2, 8 GB RAM, fansız. Yerel olarak sadece hafif işler çalışır (Piper, Apple konuşma tanıma).
- macOS 13 ve üzeri. Kullanıcının Mac'i güncel macOS'ta.
- Apple Developer ID yok. Uygulama yerel (ad hoc) imzalanır, ilk açılışta "Yine de Aç" gerekir.
- Dil Türkçe. Arayüz, ses ve hata mesajlarının hepsi Türkçe.
- Claude API, ön ödemeli bakiye ister. Kullanıcı console.anthropic.com'da hesap açıp bakiye yükler ve aylık harcama limiti koyar.
- Geliştiricinin (Claude) çalışma ortamı Linux. Mac kodunu burada derleyemez. Derleme Mac'te yapılmalı (bkz. 9).

## 6. Değerlendirilen yaklaşımlar

1. **1.0.1'i genişletmek.** En hızlısı. Ama model iş yapamaz, kalbi baştan yazmak gerekir. Kod tek dosyada ve sıkışık.
2. **Tamamen sıfırdan.** Temiz ama 1.0.1'de çözülmüş Mac işlerini tekrar yapmak demek.
3. **ATLAS 2.0: yeni kalp, eski parçalar.** Swift ile, düzenli dosyalarla yeni bir uygulama. 1.0.1'den uyanma mantığı, Türkçe metin işleme, konuşma tanıma akışı, Anahtar Zinciri ve izin metinleri alınır. **Seçilen yol bu (kullanıcı onayladı).**

Beyin: Claude (kullanıcı seçti). Ses: önce Piper, beğenilmezse Azure (kullanıcı seçti).

## 7. Tasarım

### 7.1 Kullanıcının gördüğü

- **Menü çubuğu simgesi.** ATLAS hep orada durur. Tıklayınca küçük bir sohbet penceresi açılır: yazılı geçmiş, mesaj kutusu, mikrofon düğmesi ve durum satırı ("Dinliyorum…", "Düşünüyorum…", "Konuşuyorum…").
- **Genel kısayol ⌥Space.** Hangi uygulamada olursan ol ATLAS'ı dinleme moduna alır. Uyanma sözü söylemeye gerek kalmaz.
- **Ayarlar.** Adın (ATLAS sana bununla hitap eder), Claude anahtarı, ses seçimi (Fahrettin / Fettah / DFKI) ve ses hızı, dinleme modu, bu ayki tahmini harcama, hafıza listesi (gör / sil) ve anahtarı kaldır.
- **İlk açılış sihirbazı.** 1) Adın, 2) Claude anahtarı (bakiye yükleme sayfasına bağlantıyla), 3) Ses kurulumu ("Sesi kur" düğmesi, bkz. 7.4), 4) mikrofon ve konuşma tanıma izinleri, 5) deneme: "Atlas, merhaba".

### 7.2 Dinleme ve konuşma akışı

- Konuşma tanıma: Apple'ın Speech çatısı, Türkçe (`tr-TR`). 1.0.1'deki akış temel alınır.
- **Konuşma modu:** Kısayolla ya da "Atlas …" ile başlar. ATLAS cevap verdikten sonra yaklaşık 8 saniye boyunca "Atlas" demeden devam edebilirsin. "Tamam, teşekkürler", "bu kadar" ya da ⌘. dediğinde uykuya döner.
- **"Atlas" ile uyandırma (dinleme modu):** Mac cihaz üzerinde Türkçe tanımayı destekliyorsa (çalışırken `supportsOnDeviceRecognition` ile kontrol edilir) ses Mac'ten çıkmaz ve dinleme modu süresiz açık kalabilir. Desteklemiyorsa ses Apple'ın sunucularına gider. Bu durumda dinleme modu en fazla 10 dakika açık kalır ve ekranda bu açıkça yazar. Hangi durumda olunduğu ayarlarda görünür.
- ATLAS konuşurken mikrofon tanımaya ara verir, kendi sesini duymasın diye. ⌘. konuşmayı keser.
- Sesli cevap: metin, cümle cümle Piper'a gönderilir. İlk cümle hazır olur olmaz çalmaya başlar, böylece bekleme kısalır.

### 7.3 Beyin (Claude API)

- Uç nokta: `POST https://api.anthropic.com/v1/messages`, akışlı (streaming). Araç kullanımı döngüsü: model `tool_use` döndürdükçe araç çalıştırılır, sonuç geri gönderilir. Bir turda en fazla 6 araç çağrısı yapılır.
- Modeller: varsayılan `claude-haiku-5-5`. Haiku `uzmana_sor` aracını çağırırsa ya da kullanıcı "derin düşün" derse o tur `claude-sonnet-5-5` ile yeniden yapılır.
- Sistem talimatı: ATLAS kişiliği (sakin, saygılı, hafif esprili, kısa konuşan, Türkçe), kullanıcının adı, tarih ve saat, kalıcı hafıza maddeleri, araç kuralları. Sistem talimatı ve araç tanımları istem önbelleğiyle (prompt caching) önbelleğe alınır.
- Bağlam: son 10 mesaj çifti. Daha eskisi gönderilmez.
- Çıktı sınırı: sesli turda 400 token, yazılı turda 1500.
- Hata eşlemesi (düz Türkçe):
  - 401: "Anahtar geçersiz. Ayarlar'dan yeni anahtar gir."
  - Bakiye yetersiz: "Claude hesabında bakiye kalmamış. Bakiye sayfasını açayım mı?" (bağlantıyla)
  - 429: "Çok hızlı gittik, birkaç saniye sonra tekrar dene."
  - 529 ve 5xx: "Claude şu an yoğun. Biraz sonra tekrar dene."
  - İnternet yok: "İnternete bağlanamıyorum. Yerel komutlar (zamanlayıcı, not) yine çalışır."

### 7.4 Ses (Piper)

- Kurulum, Ayarlar'daki "Sesi kur" düğmesiyle tek seferlik yapılır. Uygulamaya gömülü bir betik çalışır:
  1. `~/Library/Application Support/ATLAS/` altına `uv` aracını indirir.
  2. `uv` ile ayrı bir Python ortamı kurar ve `piper-tts[http]` paketini yükler. Paket Apple Silicon için hazır geliyor.
  3. Üç Türkçe erkek sesi indirir: `tr_TR-fahrettin-medium`, `tr_TR-fettah-medium`, `tr_TR-dfki-medium` (her biri yaklaşık 60 MB).
  - Kurulum boyunca ilerleme gösterilir. Hata olursa düz Türkçe açıklama ve "tekrar dene" seçeneği çıkar.
- ATLAS açılınca Piper'ı `127.0.0.1` üzerinde yerel bir sunucu olarak başlatır, kapanınca kapatır. Metin gönderilir, WAV olarak geri gelir ve AVAudioPlayer ile çalınır.
- `SesMotoru` arayüzü: `PiperSesi`, ileride `AzureSesi`, yedek olarak da `MacSesi` (macOS'un kendi sesi, Piper kurulmadıysa ya da çöktüyse kullanılır ve kullanıcıya söylenir).
- Not: DFKI sesinin lisansı ticari olmayan kullanım içindir. Kişisel kullanımda sorun yok, ATLAS satılırsa değişmeli.

### 7.5 Araçlar (eller)

Hepsi geri alınabilir ya da zararsız. Silme, gönderme ve komut çalıştırma yok.

| Araç | Ne yapar | Nasıl |
|---|---|---|
| `uygulama_ac(ad)` | Uygulama açar | /Applications, /System/Applications ve ~/Applications içinde benzer isim araması, NSWorkspace |
| `muzik(islem)` | Çal / duraklat / sonraki / önceki | Çalışan Music ya da Spotify'a AppleScript (ilk kullanımda macOS izin sorar) |
| `ses_duzeyi(yuzde)` | Mac'in ses seviyesi | AppleScript `set volume` |
| `hatirlatma_kur(zaman, metin)` | Apple Hatırlatıcılar'a ekler, iPhone'a da düşer, ATLAS kapalıyken de çalışır | EventKit |
| `hatirlatmalari_listele(gun)` | Bugünkü / yarınki hatırlatmalar | EventKit |
| `zamanlayici(dakika, etiket)` | Odak ya da mola zamanlayıcı | Yerel zamanlayıcı ve bildirim |
| `not_al(metin)`, `notlarda_ara(sorgu)` | ATLAS'ın kendi notları | Yerel JSON |
| `dosya_bul(sorgu)` | Dosya arar, en fazla 10 sonuç | Spotlight (NSMetadataQuery) |
| `dosya_goster(yol)` | Dosyayı Finder'da gösterir ya da belgeyi açar | NSWorkspace. Çalıştırılabilir dosyalar (.app, .command, betikler) açılmaz, sadece Finder'da gösterilir |
| `web_ara` | Güncel bilgi, hava durumu | Claude'un sunucu tarafı web arama aracı (1000 arama 10 dolar) |
| `hatirla(bilgi)`, `unut(bilgi)` | Kalıcı hafıza | Yerel JSON. Ayarlar'dan görülüp silinebilir |
| `uzmana_sor()` | Turu Sonnet'e devreder | Uygulama içi |

### 7.6 "Günaydın" özeti

Günün ilk açılışında ya da Mac uykudan ilk uyandığında, saat 05:00 ile 12:00 arasındaysa ATLAS kısa bir sesli özet verir: bugünkü hatırlatmalar ve açık notlar. Hava durumu web araması gerektirdiği için varsayılan kapalı, ayarlardan açılabilir. Özet kapatılabilir.

### 7.7 Veriler ve gizlilik

- Claude anahtarı Anahtar Zinciri'nde saklanır. Koda, dosyaya ya da loga asla yazılmaz.
- Notlar, hafıza ve harcama sayacı `~/Library/Application Support/ATLAS/` altında JSON olarak durur (şifresiz, ayarlarda bu yazar).
- Anthropic'e gidenler: yazıya dökülmüş komut, son 10 mesaj çifti, hafıza maddeleri ve araç sonuçları (örneğin dosya adları).
- Ses kaydı dosyaya yazılmaz. Piper tamamen yerel çalışır.

### 7.8 Masraf görünürlüğü

Her yanıttaki `usage` bilgisi, model fiyatlarıyla çarpılıp aylık sayaca eklenir ve ayarlarda "bu ay yaklaşık X dolar" olarak gösterilir. İlk açılış sihirbazı, Anthropic konsolunda aylık harcama limiti koymayı önerir.

## 8. Kod yapısı

Swift, AppKit (menü çubuğu ve pencere), harici bağımlılık yok.

```
ATLAS/
  App/          AtlasApp.swift, MenuBar.swift, ChatWindow.swift, SettingsWindow.swift, Onboarding.swift
  Brain/        ClaudeClient.swift, Conversation.swift, ToolRegistry.swift, Persona.swift, Pricing.swift
  Tools/        Apps.swift, Music.swift, Reminders.swift, Timer.swift, Notes.swift, Files.swift, Memory.swift
  Voice/        SpeechInput.swift, WakeWord.swift, VoiceEngine.swift, PiperVoice.swift, MacVoice.swift
  Support/      Keychain.swift, TurkishText.swift, Storage.swift, Errors.swift
  Resources/    Info.plist, ATLAS.icns, setup-voice.sh
Tests/          TurkishTextTests, WakeWordTests, ConversationTests (sahte API), ToolRegistryTests, ErrorMappingTests
build.sh        Mac'te tek komutla derleme ve ad hoc imza
```

Info.plist izin metinleri: mikrofon, konuşma tanıma, Apple Events (müzik ve ses kontrolü), hatırlatıcılar. Hepsi Türkçe.

## 9. Derleme ve teslim

Geliştirici Mac kodunu derleyemediği için iki yol var:

- **A: GitHub Actions (kullanıcı seçti).** Kod, kullanıcının GitHub hesabında bir depoda durur. Her güncellemede GitHub'ın Mac makineleri uygulamayı derler, testleri çalıştırır ve hazır `ATLAS.app` dosyasını indirilebilir olarak koyar. Derleme hatalarını geliştirici kendisi görüp düzeltir. Kullanıcının Xcode kurmasına gerek kalmaz.
- **B: Kullanıcının Mac'inde derleme.** Bir kerelik `xcode-select --install`, sonra her sürümde `./build.sh`. Derleme hataları olursa kullanıcı çıktıyı kopyalayıp geliştiriciye iletir.

## 10. Kilometre taşları

1. İskelet: menü çubuğu, pencere, anahtar ve yazılı sohbet (araçsız). Düz Türkçe hata mesajları.
2. Araçlar: uygulama, müzik, ses düzeyi, zamanlayıcı, not, dosya, web, hafıza.
3. Ses girişi: kısayol, konuşma modu, "Atlas" dinleme modu.
4. Ses çıkışı: Piper kurulumu, cümle cümle konuşma, Mac sesi yedeği.
5. Hatırlatıcılar (EventKit), "Günaydın" özeti, harcama sayacı, ilk açılış sihirbazı.

Her kilometre taşı sonunda kullanıcı hazır uygulamayı Mac'inde dener.

## 11. Geliştiriciye bırakılan kararlar

Pencere tasarımı ve renkler, sistem talimatının tam metni, benzer isim eşleştirme algoritması, zaman ifadelerinin ayrıştırılması (bu iş modele bırakılır: model ISO tarih üretir), sonuç sayıları ve zaman aşımları.

## 12. Geliştiricinin verdiği kararlar (kullanıcı kontrol etsin)

- Menü çubuğu uygulaması ve ⌥Space kısayolu.
- Hatırlatmalar Apple Hatırlatıcılar'a gider (iPhone'a da düşer).
- Dinleme modu, ses Apple'a gidiyorsa 10 dakikayla sınırlı.
- Hava durumu "Günaydın" özetinde varsayılan kapalı (masraf nedeniyle).
- Sesli cevaplar varsayılan 1-3 cümle.
- Bağlam son 10 mesaj çifti.
