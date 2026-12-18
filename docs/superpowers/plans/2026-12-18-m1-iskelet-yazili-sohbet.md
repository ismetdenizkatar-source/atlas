# ATLAS 2.0 · Kilometre Taşı 1: İskelet ve Yazılı Sohbet — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A menu-bar Mac app named ATLAS that stores the user's Claude API key in Keychain and holds a Turkish text conversation with `claude-haiku-5-5`, with plain-Turkish error messages, built and tested on GitHub's Mac runners and shipped as a downloadable `ATLAS.app`.

**Architecture:** Swift Package with two targets. `AtlasCore` (Foundation only) holds everything testable: error mapping, the Claude client behind an injectable transport, conversation/history rules, settings and secret storage protocols. `ATLAS` (AppKit executable) holds the menu-bar item and the two windows and only wires UI to `AtlasCore`. `scripts/build-app.sh` wraps the release binary into `ATLAS.app` and signs it ad hoc. GitHub Actions runs `swift test`, builds the app and uploads `ATLAS.zip`.

**Tech Stack:** Swift 5 language mode (swift-tools-version 5.10), AppKit, Foundation `URLSession` async/await, Security (Keychain), XCTest, GitHub Actions `macos-latest`.

**Spec:** `docs/superpowers/specs/2026-12-18-atlas-2-design.md` (sections 7.1, 7.3, 7.7, 8, 9, 10 item 1)

## Global Constraints

- macOS 13+ (`LSMinimumSystemVersion` 13.0); built for arm64 on `macos-latest`.
- No third-party dependencies.
- All user-facing text is Turkish.
- Bundle id `com.bruperlabs.atlas`; display name `ATLAS`; version `2.0.0-m1`; `LSUIElement` true (menu-bar app, no Dock icon).
- API: `POST https://api.anthropic.com/v1/messages`, headers `x-api-key`, `anthropic-version: 2023-06-01`, `content-type: application/json`.
- Default model `claude-haiku-5-5`; text turn `max_tokens` 1500.
- History sent: last 10 user/assistant pairs.
- API key lives only in Keychain (service `com.bruperlabs.atlas`, account `anthropic-api-key`); never written to files, logs, or UserDefaults.
- Developer machine cannot compile macOS code: every task's verification of Swift code is the CI run (`gh run watch`), not a local command.

## Review Focus

1. Key pasted with spaces or a trailing newline → stored trimmed; validation still passes.
2. User pastes their API key (`sk-ant-…`) into the chat box → message is not sent; Turkish warning shown.
3. Error response that is not Anthropic JSON (proxy HTML page, empty body) → generic Turkish message with the HTTP status, no crash.
4. Second message sent while the first is still waiting → ignored; send stays disabled until the reply or error arrives.
5. Reply whose `content` has no text blocks → shown as "Boş bir cevap geldi. Bir daha dener misin?" rather than an empty bubble.

Tests for each are in Tasks 2–4.

---

### Task 1: Package, app shell and CI pipeline

**Files:**
- Create: `Package.swift`, `Sources/AtlasCore/AtlasInfo.swift`, `Tests/AtlasCoreTests/AtlasInfoTests.swift`, `Sources/ATLAS/main.swift`, `Sources/ATLAS/AppDelegate.swift`, `Resources/Info.plist`, `scripts/build-app.sh`, `.github/workflows/build.yml`, `.gitignore`

**Interfaces:**
- Produces: `public enum AtlasInfo { public static let version: String /* "2.0.0-m1" */; public static let bundleID: String /* "com.bruperlabs.atlas" */ }`; `AppDelegate` with an `NSStatusItem` titled "ATLAS" whose menu has "ATLAS'ı Aç", "Ayarlar…", separator, "ATLAS'tan Çık" (⌘Q). Open/Settings actions are stubs until Task 5.

- [ ] **Step 1:** Test `testVersionAndBundleID` asserts `AtlasInfo.version == "2.0.0-m1"` and `AtlasInfo.bundleID == "com.bruperlabs.atlas"`.
- [ ] **Step 2:** `Package.swift`: tools 5.10, platform `.macOS(.v13)`, library `AtlasCore`, executableTarget `ATLAS` depending on `AtlasCore`, testTarget `AtlasCoreTests`.
- [ ] **Step 3:** `Info.plist` with the Global Constraints values, `CFBundleExecutable` `ATLAS`, `NSHumanReadableCopyright` "ATLAS · BruPer Labs".
- [ ] **Step 4:** `scripts/build-app.sh`: `swift build -c release --arch arm64`, assemble `build/ATLAS.app/Contents/{MacOS,Resources}`, copy binary and plist, `codesign --force --sign - --identifier com.bruperlabs.atlas build/ATLAS.app`, `codesign --verify --strict`, then `ditto -c -k --keepParent build/ATLAS.app build/ATLAS.zip`. `set -euo pipefail`.
- [ ] **Step 5:** Workflow on push to `main` and `workflow_dispatch`: checkout, `swift --version`, `swift test`, `scripts/build-app.sh`, `actions/upload-artifact` name `ATLAS` path `build/ATLAS.zip`, retention 14 days.
- [ ] **Step 6:** Commit and push. Run `gh run watch` on the new run. Expected: tests pass, artifact `ATLAS` exists (`gh run view --json artifacts`).

### Task 2: Turkish error mapping

**Files:**
- Create: `Sources/AtlasCore/AtlasError.swift`, `Tests/AtlasCoreTests/AtlasErrorTests.swift`

**Interfaces:**
- Produces: `public enum AtlasError: Error, Equatable { case missingKey, invalidKey, noCredit, permission, modelNotFound, rateLimited, overloaded, server(status: Int), offline, unexpected(status: Int), emptyReply }`; `public var turkishMessage: String`; `public var helpLink: URL?`; `public static func from(status: Int, body: Data) -> AtlasError`; `public static func from(urlError: URLError) -> AtlasError`.

Exact copy (from spec 7.3, extended):

| Case | `turkishMessage` | `helpLink` |
|---|---|---|
| missingKey | "Önce Ayarlar'dan Claude anahtarını gir." | nil |
| invalidKey | "Anahtar geçersiz. Ayarlar'dan yeni anahtar gir." | `https://platform.claude.com/settings/keys` |
| noCredit | "Claude hesabında bakiye kalmamış. Bakiye sayfasından yükleme yapabilirsin." | `https://platform.claude.com/settings/billing` |
| permission | "Bu anahtarın bu işlem için izni yok. Anthropic konsolundan anahtarı kontrol et." | keys link |
| modelNotFound | "ATLAS'ın kullandığı model bu hesapta bulunamadı." | nil |
| rateLimited | "Çok hızlı gittik, birkaç saniye sonra tekrar dene." | nil |
| overloaded | "Claude şu an yoğun. Biraz sonra tekrar dene." | nil |
| server(s) | "Claude şu an yoğun. Biraz sonra tekrar dene. (Hata \(s))" | nil |
| offline | "İnternete bağlanamıyorum. Bağlantını kontrol edip tekrar dene." | nil |
| unexpected(s) | "Beklenmedik bir hata oldu (Hata \(s)). Bir daha dener misin?" | nil |
| emptyReply | "Boş bir cevap geldi. Bir daha dener misin?" | nil |

Mapping in `from(status:body:)`: parse `{"error":{"type","message"}}` if possible. 401 or type `authentication_error` → invalidKey; message containing "credit balance" (case-insensitive) or type `billing_error` → noCredit; 403 → permission; 404 → modelNotFound; 429 → rateLimited; 529 or type `overloaded_error` → overloaded; other 5xx → server; anything else → unexpected. `from(urlError:)`: `.notConnectedToInternet`, `.networkConnectionLost`, `.cannotFindHost`, `.cannotConnectToHost`, `.timedOut` → offline; else unexpected(status: -1).

- [ ] **Step 1:** Tests: `test401IsInvalidKey`, `testCreditMessageIsNoCredit` (status 400, body `{"type":"error","error":{"type":"invalid_request_error","message":"Your credit balance is too low to access the Anthropic API."}}`), `test529IsOverloaded`, `test500IsServer`, `test418HTMLBodyIsUnexpected` (body `<html>Bad gateway</html>`, status 418 → `.unexpected(status: 418)`, message contains "418") — Review Focus 3, `testOfflineURLError`, `testNoCreditHasBillingLink`.
- [ ] **Step 2:** Implement. **Step 3:** push, `gh run watch` → green. **Step 4:** commit is the push.

### Task 3: Claude client

**Files:**
- Create: `Sources/AtlasCore/ClaudeClient.swift`, `Sources/AtlasCore/HTTPTransport.swift`, `Tests/AtlasCoreTests/ClaudeClientTests.swift`

**Interfaces:**
- Consumes: `AtlasError` (Task 2).
- Produces:
  - `public protocol HTTPTransport { func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) }`; `public struct URLSessionTransport: HTTPTransport` (timeout 60 s).
  - `public struct ChatMessage: Equatable, Codable { public enum Role: String, Codable { case user, assistant }; public let role: Role; public let text: String }`
  - `public struct ClaudeReply: Equatable { public let text: String; public let inputTokens: Int; public let outputTokens: Int }`
  - `public final class ClaudeClient { public init(apiKey: String, transport: HTTPTransport, model: String = "claude-haiku-5-5"); public func send(system: String, messages: [ChatMessage], maxTokens: Int) async throws -> ClaudeReply; public func validateKey() async throws }`
- `validateKey()` calls `GET https://api.anthropic.com/v1/models/claude-haiku-5-5` (no token cost); 200 → success, else throws mapped `AtlasError`.
- `send` joins all `content` blocks with `type == "text"`; if the joined text is empty after trimming, throws `.emptyReply` (Review Focus 5). Non-2xx → `AtlasError.from(status:body:)`; thrown `URLError` → `AtlasError.from(urlError:)`.

- [ ] **Step 1:** Tests with a `FakeTransport` that records the request and returns canned data:
  - `testRequestShape`: method POST, URL `https://api.anthropic.com/v1/messages`, headers `x-api-key` = key, `anthropic-version` = `2023-06-01`; JSON body has `model` `claude-haiku-5-5`, `max_tokens` 1500, `system`, `messages[0] == {"role":"user","content":"Merhaba"}`.
  - `testParsesTextAndUsage`: response `{"content":[{"type":"text","text":"Selam!"}],"usage":{"input_tokens":12,"output_tokens":3}}` → `ClaudeReply(text: "Selam!", inputTokens: 12, outputTokens: 3)`.
  - `testNoTextBlocksThrowsEmptyReply`: `{"content":[],"usage":{...}}` → `.emptyReply`.
  - `testErrorStatusMapped`: 401 → `.invalidKey`.
  - `testValidateKeyHitsModelsEndpoint`: GET to `/v1/models/claude-haiku-5-5`.
- [ ] **Step 2:** Implement. **Step 3:** push, `gh run watch` → green.

### Task 4: Conversation rules and persona

**Files:**
- Create: `Sources/AtlasCore/Conversation.swift`, `Sources/AtlasCore/Persona.swift`, `Tests/AtlasCoreTests/ConversationTests.swift`

**Interfaces:**
- Consumes: `ClaudeClient`, `ChatMessage`, `ClaudeReply`, `AtlasError`.
- Produces:
  - `public enum Persona { public static func systemPrompt(userName: String?, now: Date, timeZone: TimeZone) -> String }` — Turkish persona: name ATLAS, built by BruPer Labs, calm/respectful/lightly witty, concise (short answers unless asked for detail), never claims to have done something it cannot do (in M1 it can only talk), addresses the user by name when known, includes the current date and time formatted `d MMMM yyyy EEEE, HH:mm` in `tr_TR`.
  - `public enum InputCheck: Equatable { case ok(String), ignore, looksLikeKey, tooLong }` and `public static func check(_ raw: String) -> InputCheck` on `Conversation`: trims; empty → `.ignore`; contains `sk-ant-` → `.looksLikeKey` (Review Focus 2); over 12000 characters → `.tooLong`; else `.ok(trimmed)`.
  - `@MainActor public final class Conversation { public init(client: ClaudeClient, userName: String?); public private(set) var history: [ChatMessage]; public private(set) var isWaiting: Bool; public func send(_ text: String) async throws -> String; public func reset() }`
  - `send`: if `isWaiting` returns without sending (throws nothing, returns "") — Review Focus 4; sets `isWaiting`, sends the last 20 messages (10 pairs) plus the new one, appends user and assistant messages only on success, clears `isWaiting` in `defer`.
  - Messages for user-visible copy: `looksLikeKey` → "API anahtarını sohbete yazma. Ayarlar'a yapıştır."; `tooLong` → "Mesaj çok uzun. Daha kısa parçalar hâlinde gönder."

- [ ] **Step 1:** Tests: `testEmptyIgnored`, `testKeyBlocked` ("benim anahtarım sk-ant-api03-xyz" → `.looksLikeKey`), `testTooLong`, `testHistoryTrimmedToTenPairs` (after 12 exchanges with a fake transport, the 13th request carries 21 messages), `testFailedSendDoesNotAppend`, `testConcurrentSendIgnored`, `testPersonaContainsNameAndDate` (name "Deniz", fixed date 18 Dec 2026 21:00 Europe/Istanbul → prompt contains "Deniz" and "18 Aralık 2026").
- [ ] **Step 2:** Implement. **Step 3:** push, `gh run watch` → green.

### Task 5: Settings and secret storage

**Files:**
- Create: `Sources/AtlasCore/Settings.swift`, `Sources/AtlasCore/SecretStore.swift`, `Tests/AtlasCoreTests/SettingsTests.swift`

**Interfaces:**
- Produces:
  - `public protocol SecretStore { func read() -> String?; func write(_ value: String) throws; func delete() throws }`; `public struct KeychainSecretStore: SecretStore` (service/account from Global Constraints, `kSecClassGenericPassword`, `kSecAttrAccessibleAfterFirstUnlock`); `public final class MemorySecretStore: SecretStore` for tests.
  - `public final class Settings { public init(defaults: UserDefaults, secrets: SecretStore); public var userName: String? /* UserDefaults key "userName", trimmed, empty → nil */; public var apiKey: String? { get }; public func saveKey(_ raw: String) throws /* trims whitespace and newlines; empty → AtlasError.missingKey */; public func removeKey() throws; public var hasKey: Bool }`

- [ ] **Step 1:** Tests with `MemorySecretStore` and `UserDefaults(suiteName:)`: `testKeyIsTrimmed` (" sk-ant-abc\n" → "sk-ant-abc") — Review Focus 1, `testEmptyKeyRejected`, `testRemoveKey`, `testBlankNameIsNil`, `testKeyNeverInDefaults` (after `saveKey`, no UserDefaults value contains "sk-ant").
- [ ] **Step 2:** Implement. **Step 3:** push, `gh run watch` → green.

### Task 6: Windows and wiring

**Files:**
- Create: `Sources/ATLAS/ChatWindowController.swift`, `Sources/ATLAS/SettingsWindowController.swift`
- Modify: `Sources/ATLAS/AppDelegate.swift`

**Interfaces:**
- Consumes: `Settings`, `KeychainSecretStore`, `ClaudeClient`, `URLSessionTransport`, `Conversation`, `AtlasError`.

Behavior (no unit tests; AppKit — verified by CI build and by the user on their Mac):
- Launch: if `!settings.hasKey`, open Settings; else open Chat.
- **Chat window** (420×560, title "ATLAS"): scrolling read-only transcript where each entry is a bold speaker label ("SEN" / "ATLAS" / "BİLGİ") followed by the text; selectable text. Input field plus "Gönder" button (Return sends). Status line: "Hazır" / "Düşünüyorum…". While waiting, button and field disabled. `InputCheck` results other than `.ok` show a "BİLGİ" entry with the copy from Task 4 and send nothing. Errors show a "BİLGİ" entry with `turkishMessage`; when `helpLink` exists, a "Sayfayı aç" button under it opens the link. Menu items: "Yeni Sohbet" (⌘N) calls `reset()` and clears the transcript.
- **Settings window** (420×300, title "ATLAS Ayarları"): "Adın" text field; "Claude anahtarı" `NSSecureTextField` (placeholder "sk-ant-…" ; shows "Kayıtlı ✓" label when a key exists); buttons "Kaydet ve Dene", "Anahtarı Kaldır", "Anahtar oluştur" (opens keys link), "Bakiye" (opens billing link). "Kaydet ve Dene": saves name, saves key if field non-empty, runs `validateKey()`, shows "Bağlantı tamam ✓" or the error message. On success, opens the chat window.
- Status-item menu actions now open the two windows (`NSApp.activate(ignoringOtherApps: true)` first).
- A fresh `ClaudeClient`/`Conversation` is created whenever the key or name changes.

- [ ] **Step 1:** Implement both controllers and wiring.
- [ ] **Step 2:** Push, `gh run watch` → build green, artifact present.
- [ ] **Step 3:** Download artifact (`gh run download <id> -n ATLAS`), send `ATLAS.zip` to the user with Turkish first-open instructions (Sistem Ayarları → Gizlilik ve Güvenlik → Yine de Aç) and the manual checklist: settings open on first launch; key saves and "Bağlantı tamam ✓"; "Merhaba" gets a Turkish reply; pasting the key in chat is blocked; Wi-Fi off gives the offline message.
