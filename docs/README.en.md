<div align="center">

<a href="https://chirp.youzifeile.com/en/">
  <img src="../Client/apple/macOS/Assets.xcassets/AppIcon.appiconset/icon_256x256.png" alt="Chirp V6 Sea-Salt Seagull Logo" width="84" height="84">
</a>

# Chirp · V6

**Put a lock on your voice · Self-hosted, full-stack post-quantum end-to-end encrypted (PQC E2EE) & deniable voice rooms**

<p>
  <a href="../README.md"><strong>简体中文</strong></a>
  &nbsp;|&nbsp;
  <strong>English</strong>
</p>

<p>
  <a href="https://github.com/YouZiFeiLe/Chirp/releases"><img src="https://img.shields.io/github/v/release/YouZiFeiLe/Chirp?display_name=tag&style=for-the-badge&color=095EB5&label=Release" alt="Latest Release"></a>
  <a href="https://github.com/YouZiFeiLe/Chirp/stargazers"><img src="https://img.shields.io/github/stars/YouZiFeiLe/Chirp?style=for-the-badge&color=1559AC&label=Stars" alt="GitHub Stars"></a>
  <a href="https://github.com/YouZiFeiLe/Chirp/commits/main"><img src="https://img.shields.io/github/last-commit/YouZiFeiLe/Chirp?style=for-the-badge&color=086787&label=Last%20Commit" alt="Last Commit"></a>
  <a href="https://hub.docker.com/r/youzifeile/chirp-server"><img src="https://img.shields.io/docker/pulls/youzifeile/chirp-server?style=for-the-badge&logo=docker&logoColor=white&color=2496ED&label=Docker%20Pulls" alt="Docker Pulls"></a>
  <a href="https://github.com/YouZiFeiLe/Chirp/issues"><img src="https://img.shields.io/github/issues/YouZiFeiLe/Chirp?style=for-the-badge&color=d97706&label=Issues" alt="Open Issues"></a>
  <a href="../LICENSE"><img src="https://img.shields.io/badge/License-AGPL--3.0--only-B0233F?style=for-the-badge" alt="AGPL-3.0-only"></a>
</p>

<p>
  <a href="../Client/apple/"><img src="https://img.shields.io/badge/macOS_27+-Apple_Silicon-12243B?style=flat-square&logo=apple&logoColor=white" alt="macOS Client"></a>
  <a href="../Client/apple/"><img src="https://img.shields.io/badge/iOS_27+-arm64-1E3A5F?style=flat-square&logo=apple&logoColor=white" alt="iOS Client"></a>
  <a href="../Client/android/"><img src="https://img.shields.io/badge/Android_15+-Jetpack_Compose-165F7A?style=flat-square&logo=android&logoColor=white" alt="Android Client"></a>
  <a href="../Client/windows/"><img src="https://img.shields.io/badge/Windows_10_1809%2B_%2F_11-WinUI_3_%2B_Go-0078D4?style=flat-square&logo=windows11&logoColor=white" alt="Windows Client"></a>
  <a href="../Client/apple/MLS/native/"><img src="https://img.shields.io/badge/Crypto-ML--KEM--1024_%C2%B7_ML--DSA--87_%C2%B7_OpenMLS_0x0022-095EB5?style=flat-square&logo=rust&logoColor=white" alt="Post-Quantum Rust Core"></a>
  <a href="../verification/mls/"><img src="https://img.shields.io/badge/Verification-Kani_%C2%B7_TLA%2B_%C2%B7_TLC-0F766E?style=flat-square" alt="Formal Verification"></a>
  <a href="https://chirp.youzifeile.com/en/"><img src="https://img.shields.io/badge/Docs-chirp.youzifeile.com-10634D?style=flat-square&logo=vitepress&logoColor=white" alt="Documentation"></a>
</p>

<p>
  <a href="https://getchirp.youzifeile.com/"><strong>📦 Download Clients</strong></a>
  &nbsp;·&nbsp;
  <a href="https://chirp.youzifeile.com/en/hosting/"><strong>🚀 Deploy Your Server</strong></a>
  &nbsp;·&nbsp;
  <a href="https://chirp.youzifeile.com/en/guide/first-call"><strong>🎙️ User Guide</strong></a>
  <br>
  <a href="https://chirp.youzifeile.com/en/changelog/2027-01-01-b1-beta"><strong>📋 Beta Changelog</strong></a>
  &nbsp;·&nbsp;
  <a href="https://chirp.youzifeile.com/en/reference/e2ee-v6"><strong>🔐 V6 Post-Quantum E2EE</strong></a>
  &nbsp;·&nbsp;
  <a href="https://chirp.youzifeile.com/en/reference/deniability"><strong>🎭 Deniability Design</strong></a>
  &nbsp;·&nbsp;
  <a href="https://chirp.youzifeile.com/en/reference/formal-verification"><strong>✅ Formal Verification</strong></a>
</p>

<picture>
  <source media="(max-width: 600px)" srcset="../Client/Branding/chirp-cover-mobile.webp">
  <img src="../Client/Branding/chirp-cover.webp" alt="Chirp V6 Salt and Coast cover with a gull over sunlit waves, a six-person voice call and chat messages on macOS, and the room list on iOS" width="1500">
</picture>

<sub>Chirp V6 "Salt / Coast" native macOS & iOS interfaces</sub>

</div>

---

> **Compliance & Legal Notice**
>
> This project is released for technical sharing. The author does not operate any public communication service, does not provide ongoing technical support, and receives no revenue or consideration. Before using this project, please read [`COMPLIANCE.md`](./COMPLIANCE.md), which sets out the project's positioning, cryptography export-control posture, GDPR alignment, and use boundaries under PRC law. By using, copying, distributing, or deploying this project, you acknowledge that you have read and understood that document in its entirety.

## 🎉 Chirp V6 Enters Beta: `2027.1.1.B1-beta`

Chirp V6 has officially reached its first Beta release ([`2027.1.1.B1-beta`](https://github.com/YouZiFeiLe/Chirp/releases/tag/2027.1.1.B1-beta), client `2027.1.1` build `1`), shipping **prebuilt native installers for all four platforms** alongside a **prebuilt Docker server image**—ready for everyday calls with friends:

- **Ready out of the box**: Grab prebuilt macOS, Windows, Android, and iOS/iPadOS packages from the **[Official Download Page](https://getchirp.youzifeile.com/)** or [GitHub Releases](https://github.com/YouZiFeiLe/Chirp/releases/tag/2027.1.1.B1-beta), and stand up your server with `youzifeile/chirp-server:2027.1.1.B1-beta` + `livekit/livekit-server:v1.14.1`.
- **A calmer upgrade cadence**: Unlike the Alpha phase where nearly every release was a full breaking rewrite, `2027.1.1.B1-beta` marks the move toward fewer breaking updates so you and your group can upgrade at your own pace (protocol or storage changes can still happen occasionally during Beta, so check each release's notes first).
- **What's new in this milestone**: Media transport hardening with **WebRTC DTLS 1.3 hybrid post-quantum `X25519MLKEM768`**, the **Salt / Coast** visual redesign across every client, `chirp-room-security-v1` room security and `chirp-voice-tree-v2` 60-second seamless rotation, self-service account deletion on all platforms, and built-in local update checks. See the [Beta Changelog](https://chirp.youzifeile.com/en/changelog/2027-01-01-b1-beta) and [Client Screenshot Gallery](https://chirp.youzifeile.com/en/guide/gallery).

## 👋 A Note from the Author & Why Chirp Exists

> I originally started building **Chirp** to replace the TeamSpeak setup I was using with friends.
>
> Not because TeamSpeak wasn't good—its audio quality and noise suppression really are great—but its biggest pain points were **no end-to-end encryption (E2EE)** and **closed source**. That's how **Chirp** was born: I tried my best to keep the same crisp audio quality and noise suppression while making self-hosting approachable and day-to-day calls effortless.
>
> With the breaking overhaul to **V6**, the entire transport and E2EE stack has moved onto **NIST-standardized post-quantum primitives (ML-KEM-1024 + ML-DSA-87 + OpenMLS `0x0022`)**, adding **60-second automatic group rebuilds × a per-frame binary-tree voice ratchet**, deliberate **message-source cryptographic deniability**, and the fresh **Salt (`v1.0.1`)** visual design. It doesn't try to copy Element's sprawling feature surface, yet it gives close friends a room where you never have to wonder whether your conversation is private.
>
> Voice media routing is handled by a self-hosted **LiveKit** SFU, paired with **RNNoise** across every client (plus **Sonora AEC3 + AGC2** software echo cancellation and adaptive gain on Windows).
>
> **With huge thanks to Astra and help from AI, I managed to build the Go backend, shared Rust post-quantum core, and native clients solo.** If you spot a bug or rough edge, feel free to open an [Issue](https://github.com/YouZiFeiLe/Chirp/issues). For suspected security vulnerabilities, please follow the [security policy](../.github/SECURITY.md#english) to report privately.
>
> Solo-maintaining a Go server, a Rust cryptographic core, and multiple native platforms is still a heavy lift—suggestions, ideas, and pull requests are all warmly welcome!

For local development, testing, and pull requests, see the [contributing guide](CONTRIBUTING.en.md).

[Client Privacy Policy & Contact](../PRIVACY.md) · [Official Apple Distribution](../APP_STORE_DISTRIBUTION.md)

---

## 🔐 E2EE and Post-Quantum Tunnels

When Alice and Bob join the same room, their devices use **OpenMLS `0x0022`** to derive separate keys for chat and voice. **Neither the Chirp server nor LiveKit ever holds those room keys—they only forward ciphertext.**

![Alice and Bob each have a post-quantum tunnel to the Chirp server for signaling and encrypted messages. LiveKit forwards encrypted voice frames over a separate connection.](../Client/Branding/chirp-encryption.svg)

- **Chat and signaling (teal)** — Each device opens its own inner post-quantum TLS 1.3 tunnel to the Chirp server over `WSS /v6/tunnel`. The server routes room signaling, while chat messages and attachments stay end-to-end encrypted in transit between tunnels and are decrypted only on the recipient's device.
- **Real-time voice (gold)** — Alice's device encrypts every Opus frame with a fresh per-frame AES-256-GCM key, and LiveKit forwards the encrypted frames over WebRTC (`7882/UDP`) outside the control tunnel. Where supported by both peers, WebRTC media transport also prefers **DTLS 1.3 with hybrid post-quantum key exchange (`X25519MLKEM768`)**, layering transport-level post-quantum defense beneath per-frame voice E2EE.

---

## ✨ V6 Technical Highlights

| Pillar | V6 Architecture & Cryptographic Design | Deep Dive |
| :--- | :--- | :--- |
| **Full-Stack Post-Quantum Crypto** | Inner zero-downgrade **ML-KEM-1024 + ML-DSA-87 + AES-256-GCM TLS 1.3** tunnel, HTTP/2, and deterministic CBOR over `WSS /v6/tunnel`; offline `ML-DSA-87` site root (`.chirproot`), COSE_Sign1 device certificate chains (`≤ 8`), in-room 4-packet commit-reveal `ML-KEM-1024` PQ-SAS, pairwise `pqKK`, and **OpenMLS `0x0022`** with zero classical fallback, plus **WebRTC DTLS 1.3 `X25519MLKEM768`** on the media path | [Architecture & PQ Tunnel](https://chirp.youzifeile.com/en/reference/architecture) · [Site PKI](https://chirp.youzifeile.com/en/reference/identity-and-pki) |
| **60s Seamless Rekey × 16-Level Voice Ratchet** | Powered by `chirp-voice-tree-v2`: even on a static roster, rooms automatically rebuild a fresh OpenMLS group every **60 seconds**—pre-staging the next epoch ~12s early and piggybacking the first permit on `switch` so speech never hiccups (`120s` hard cutoff, **`0 ms`** cutoff on leave or revocation); per round, each speaker uses a **65,536-slot, 16-level binary tree** (`≤ 17` frontier slots in memory) that derives and immediately zeroizes a unique AES-256-GCM leaf key per Opus frame, with a 32-slot / 500 ms out-of-order window and 37-byte `audio_boxes` silent pruning | [V6 Post-Quantum E2EE](https://chirp.youzifeile.com/en/reference/e2ee-v6) |
| **Message-Source Deniability** | Long-term `ML-DSA-87` keys never sign chats, voice frames, login receipts, or admin confirmations; per-round ephemeral OpenMLS leaf keys carry no long-term binding certificate; group chat uses per-recipient symmetric **`HMAC-SHA384`** derived from `pqKK`, verified by 3-peer boundary suites and a **10-peer offline deniability simulation** (`TestRoomDeniabilitySimulation`) | [Cryptographic Deniability](https://chirp.youzifeile.com/en/reference/deniability) |
| **Formal Verification of Shared Core** | Staged formal verification for the four-platform Rust cryptographic core (`chirp-mls-native`), combining **Kani** (`#[cfg(kani)]` proofs directly on production code, excluded from release builds), **TLA+/TLC** finite-model checking, shared JSON trace replays, and `--mutations` negative controls; Batch 1 (Phases 1–4) is hardened and signed off by the developer, passing **42 Kani harnesses**, **234 reachability covers**, **11 TLC configs** (1,962,901 distinct states), **87 Rust replays** (131 library unit tests), **14 self-tests**, and **3 automated mutation controls**, catching and fixing 4 timing/commit-boundary defects plus 2 cleanup-order hardenings; Batch 2 (Phase 5) is scoped across 15 tasks covering chat chains, `pqKK`/`SAS` (ProVerif), and C-FFI memory safety (Miri) | [Formal Verification](https://chirp.youzifeile.com/en/reference/formal-verification) · [`verification/mls/`](../verification/mls/) |
| **Minimal Surface, Room Security v1 & Native Admin** | Removes Passkeys, separate `authorization.db`, and public web admin (`/rtc` and `/admin` return `404`); single SQLite **`schema 102`** (`3.54.1`), `chirp-room-security-v1` first-packet lock, bounded `CBOR-seq` authorization directory, eligibility auto-admission with encrypted in-room verification reports, and self-service account deletion on all platforms (`409 LAST_ADMIN` guard + CBOR `null` `0xf6`); runs in a shell-less `scratch` container (`65532:65532`, `read_only`, `logging: { driver: none }`, 7-day daily JSONL) with all governance inside in-app **HTTP 428 two-step Space Management** | [Space Management](https://chirp.youzifeile.com/en/hosting/admin-console) · [Security Audit](https://chirp.youzifeile.com/en/reference/security-audit) |
| **Four Native Clients + Salt / Coast Design** | Apple (`macOS / iOS / iPadOS 27+`), Android (`15+` Jetpack Compose M3), and Windows (`Win10 1809+` / `Win11 x64`, `.NET 11` WinUI 3 + Go IPC) share one **Rust `1.101.0`** core (`CHIRP_FRAME_ABI = 2`, unmodified upstream `openmls`), the **Salt / Coast** visual language, and built-in local update checks | [Salt Design & Shared Core](https://chirp.youzifeile.com/en/clients/shared-and-design) · [Screenshot Gallery](https://chirp.youzifeile.com/en/guide/gallery) |

---

## ✅ Formal Verification of the Shared Core

To back up the four-platform shared Rust cryptographic core ([`chirp-mls-native`](../Client/apple/MLS/native/Cargo.toml)) with mathematical and mechanical checks, Chirp runs a staged **formal verification** effort. All proof modules, TLA+ models, shared traces, and verification scripts are published openly in this repository—see the full **[Formal Verification Guide](https://chirp.youzifeile.com/en/reference/formal-verification)** for methodology, boundaries, and detailed results.

- **Three-layer closed loop**: **Kani** (CBMC / CaDiCaL / Z3) proves properties directly against production Rust functions behind `#[cfg(kani)]` (never shadow copies, and zero proof files enter release builds); **TLA+ / TLC** exhaustively explores asynchronous reordering and read/write lock interleavings; and **shared JSON trace replays**, built-in `--mutations` automated negative controls, and differential checks keep the models locked step-for-step to the real Rust / C-FFI implementation.
- **Batch 1 (Phases 1–4) is hardened, locally re-verified, and reviewed and signed off by the developer / protocol maintainer**: Covers report counters and conflict revisions (`K1`/`R1`), one-shot tickets and permit deadlines (`P1`), the 16-level voice key tree and pre-commit receive checks (`V1`/`V2`), and atomic rotation with five-checkpoint delivery handoff (`A1`/`A2`). The suite passed **42 Kani proof harnesses**, **234 reachability covers** (14,288 / 14,395 checks passed, zero unreachable project assertions), **11 TLC finite-model configurations** (**26,006,419** generated states, **1,962,901 distinct states** summed across independent runs, and **124 path witnesses**), **87 shared Rust replays** (within **131** passing library unit tests), **14 harness self-tests**, and **3 built-in `--mutations` controls**—catching and fixing **4 real timing and commit-boundary defects** (premature voice-leaf consumption on final-sample failure via `Receipt::check_receive_commit`, ordinary renewals extending an already-issued previous-round receipt via `Receipt::for_delivery`, mid-flight permit shortening followed by renewal reviving lost receipt time via a 32-slot `ReceiptHistory` without altering C ABI, and rejected short permits mutating audio/tree state via staged commits in `Session::finish_permit`), plus **2 cleanup-order hardenings** (closing expired authorizations even on duration overflow, and immediately zeroing directional send keys on `u64::MAX` seal failures). Wire protocol, C ABI, and existing test vectors remain unchanged.
- **Batch 2 (Phase 5) is scoped and ready for implementation**: Anchored on the hardened, signed-off Batch 1 baseline and broken into 15 tasks (`5.01–5.15`) across six tracks, expanding verification to full cross-purpose key separation, group chat chains and the 16 KiB packet bound, **ProVerif** protocol proofs for `pqKK` and short-code `SAS`, identity status and the post-quantum TLS 1.3 tunnel, v2 `.chirpkey`/`.chirproot` recovery files, and **Miri** memory-safety checks across the 60 control operations and C-FFI boundary.

> [!NOTE]
> **Candor & Scope**: Batch 1 has been reviewed and signed off by the developer / protocol maintainer; however, developer sign-off, finite models, and bounded proofs cannot replace an independent third-party commercial security audit. See [What is proven—and what stays outside the boundary](https://chirp.youzifeile.com/en/reference/formal-verification#boundaries) for all explicit assumptions.

### Verification Files in This Repository

| Layer | Repository Path | Contents |
| :--- | :--- | :--- |
| **TLA+ Models, Traces & Runner** | [`verification/mls/`](../verification/mls/) | [`Permit.tla`](../verification/mls/Permit.tla), [`Delivery.tla`](../verification/mls/Delivery.tla), [`Targets.tla`](../verification/mls/Targets.tla), [`Switch.tla`](../verification/mls/Switch.tla), [`Handoff.tla`](../verification/mls/Handoff.tla), and 11 `.cfg` configs; abstract set model [`ratchet.rs`](../verification/mls/ratchet.rs); shared `*-traces.json` traces; one-command runner with `--mutations` in [`verify.py`](../verification/mls/verify.py), 14 self-tests in [`test-verify.py`](../verification/mls/test-verify.py), standalone 2-slot CBMC reproducer [`diagnostics/cbmc-slot.c`](../verification/mls/diagnostics/cbmc-slot.c), and LF pinning in [`.gitattributes`](../.gitattributes) |
| **Kani Proof Modules (`#[cfg(kani)]`)** | [`Client/apple/MLS/native/src/`](../Client/apple/MLS/native/src/) | [`reports/proofs.rs`](../Client/apple/MLS/native/src/reports/proofs.rs), [`reports/ledger/proofs.rs`](../Client/apple/MLS/native/src/reports/ledger/proofs.rs), [`reports/rotation/proofs.rs`](../Client/apple/MLS/native/src/reports/rotation/proofs.rs), [`voice/session/proofs.rs`](../Client/apple/MLS/native/src/voice/session/proofs.rs), [`voice/tree/proofs.rs`](../Client/apple/MLS/native/src/voice/tree/proofs.rs), [`voice/progress/proofs.rs`](../Client/apple/MLS/native/src/voice/progress/proofs.rs) |
| **Shared-Trace Rust / C-FFI Replays** | [`Client/apple/MLS/native/src/`](../Client/apple/MLS/native/src/) | [`permit_replay.rs`](../Client/apple/MLS/native/src/voice/session/tests/permit_replay.rs), [`delivery_replay.rs`](../Client/apple/MLS/native/src/voice/session/tests/delivery_replay.rs), [`handoff_replay.rs`](../Client/apple/MLS/native/src/voice/session/tests/handoff_replay.rs), [`switch_replay.rs`](../Client/apple/MLS/native/src/room/tests/report_rounds/switch_replay.rs), [`rollover.rs`](../Client/apple/MLS/native/src/reports/ledger/rollover.rs) |

### Reproduce Locally (macOS / Linux)

No account, server, or signing key is needed to rerun all Batch 1 proofs, model checks, replays, and 3 isolated V1 mutation controls from the public source tree (`--setup` downloads and SHA-256-verifies pinned Kani `0.69.0`, TLC `v1.8.0`, and Z3 `4.15.4` into `.build/verification-mls/`; `--mutations` is optional on routine runs; [`.gitattributes`](../.gitattributes) pins all 84 verification inputs to LF for cross-platform SHA-256 parity; requires Python 3.8+, Rust `1.101.0`, a native C toolchain, and Java—see [Reproduce locally and verify input fingerprints](https://chirp.youzifeile.com/en/reference/formal-verification#reproduce)):

```sh
python3 verification/mls/verify.py --setup --mutations
python3 -B verification/mls/test-verify.py -v
```

---

## 🚀 Download Clients & Deploy Your Server

> [!CAUTION]
> **Upgrade & Compatibility Notice**
> - **From V5 (`schema 100`) or early V6 Alpha (`schema 101`)**: There is no in-place upgrade path. Archive your old deployment separately, spin up `2027.1.1.B1-beta` in a fresh directory and origin, and re-register/re-verify with V6 Beta clients.
> - **From the Dec 24 source preview (`2026.12.24.B1-alpha`, `schema 102`)**: Read the [Upgrades, Backup & Migration Guide](https://chirp.youzifeile.com/en/hosting/maintenance) first (back up → upgrade server + LiveKit `v1.14.1` → update clients), and note the Android `versionCode` change (`51 → 7`) which can trigger a downgrade block over an older self-built APK.

### Client Downloads (`2027.1.1`, build `1`)

Joining a friend's server? Grab prebuilt installers from the **[Official Download Page](https://getchirp.youzifeile.com/)** or [GitHub Releases](https://github.com/YouZiFeiLe/Chirp/releases/tag/2027.1.1.B1-beta), and see the [Install & Update Guide](https://chirp.youzifeile.com/en/guide/clients) for verification steps:

| Platform | Requirements | Core Stack | Distribution & Notes |
| :--- | :--- | :--- | :--- |
| **Apple** ([`Client/apple/`](../Client/apple/)) | macOS / iOS / iPadOS `27.0+` (Apple silicon on Mac) | Swift 6 + 5 LiveKit Swift `2.21.0` patches + WebRTC `150.7871.10` + `ChirpVoiceReceiver.mm` + RNNoise `0.2` | DMG installer on macOS (direct-download build includes local update checks); download-page IPA for iOS/iPadOS is unsigned (install via store, ad hoc, or self-signing) |
| **Android** ([`Client/android/`](../Client/android/)) | Android `15+` (API `35–37`, `arm64-v8a` Release) | Jetpack Compose M3 + `libchirp_mls.so` + LiveKit Android `2.32.0` + WebRTC `150.7871.10` + Core-Telecom | Signed APK (`versionCode: 7`, verify fingerprint with `apksigner`) with built-in local update checks |
| **Windows** ([`Client/windows/`](../Client/windows/)) | Windows 10 `1809 (17763)+` (incl. LTSC 2019) / Win11 `x64` | `.NET 11` WinUI 3 + `Chirp.Protocol.exe` + `chirp_mls_native.dll` + LiveKit Go `2.20.1` / Pion DTLS `4.0.4` + Sonora AEC3/AGC2 + RNNoise + Inno Setup 7 | Self-contained EXE setup (unsigned; verify SHA-256 via docs before running), with custom install directory & local update checks |

### Server Deployment (`Linux x86_64` · Docker Compose `≥ 2.23.1`)

Built with **Go `1.27.5`** and published as `youzifeile/chirp-server:2027.1.1.B1-beta` (paired with `livekit/livekit-server:v1.14.1`). Only **`443/TCP`** (HTTPS / WSS `/v6/tunnel` / 1 MiB attachment chunks, plus `80/TCP` when using HTTP-01) and bidirectional **`7882/UDP`** (direct LiveKit encrypted voice) need to be publicly reachable.

- **Prebuilt Image (Recommended)**: Configure `.env` alongside root [`compose.yaml`](../compose.yaml), then run:
  ```sh
  sh deploy/start.sh
  ```
- **Source Build**: Use [`deploy/compose.yaml`](../deploy/compose.yaml) and run `sh start.sh` inside `deploy/` (or run manual `chirp init` directly against offline removable media).
- **Mandatory First-Run Handoff**: After empty-site auto-initialization, **immediately download, SHA-256 verify, and store separately offline** `root-backup/server-root.chirproot` and `root-backup/root-password.txt`, then **delete `root-backup/` from the server**.
- **Bootstrap First Admin**: Run `docker compose exec app chirp invite` → register and read-back verify `.chirpkey` on a client → approve once on the host via `docker compose exec app chirp admin bootstrap --request <64-hex>` after checking the 96-hex SHA-384 fingerprint → activate on the original device to enter **Space Management**. For annual online certificate renewal see [Renew Online Certificate](https://chirp.youzifeile.com/en/hosting/renewal); for full setup details see [`deploy/README.md`](../deploy/README.md) and the [Self-Hosting Guide](https://chirp.youzifeile.com/en/hosting/).

---

## 📚 Official Knowledge Base (106 Bilingual Pages · 25+ Interactive Diagrams)

Everything from first-time member setup and Docker self-hosting to annual cert renewal, post-quantum crypto formulas, deniability experiments, searchable error codes, and native build instructions lives on the docs site—and you can copy the homepage **[Ask Your AI prompt](https://chirp.youzifeile.com/en/#ask-ai)** or point an online AI to **[`llms.txt`](https://chirp.youzifeile.com/llms.txt)** to look up answers grounded in the docs:

- 📖 **English Docs**: **[https://chirp.youzifeile.com/en/](https://chirp.youzifeile.com/en/)**
- 📖 **中文知识库**: **[https://chirp.youzifeile.com](https://chirp.youzifeile.com)**

| Looking to… | Recommended Starting Points |
| :--- | :--- |
| 🎙️ **Join a friend's server** | [First Call](https://chirp.youzifeile.com/en/guide/first-call) · [Install & Update](https://chirp.youzifeile.com/en/guide/clients) · [Client Gallery](https://chirp.youzifeile.com/en/guide/gallery) · [Devices, Recovery & Deletion](https://chirp.youzifeile.com/en/guide/devices) |
| 🖥️ **Self-host & operate V6** | [Docker Quick Start](https://chirp.youzifeile.com/en/hosting/) · [In-App Space Management](https://chirp.youzifeile.com/en/hosting/admin-console) · [Annual Cert Renewal](https://chirp.youzifeile.com/en/hosting/renewal) · [Upgrades, Backup & Migration](https://chirp.youzifeile.com/en/hosting/maintenance) |
| 🔐 **Audit PQC E2EE & deniability** | [V6 Post-Quantum E2EE](https://chirp.youzifeile.com/en/reference/e2ee-v6) · [Cryptographic Deniability](https://chirp.youzifeile.com/en/reference/deniability) · [Formal Verification](https://chirp.youzifeile.com/en/reference/formal-verification) · [Architecture & PQ Tunnel](https://chirp.youzifeile.com/en/reference/architecture) · [Security Audit](https://chirp.youzifeile.com/en/reference/security-audit) |
| 🛠️ **Troubleshoot, inspect APIs & build** | [Error Code Lookup](https://chirp.youzifeile.com/en/reference/error-codes) · [Ask Your AI](https://chirp.youzifeile.com/en/#ask-ai) · [V6 API & Native ABI](https://chirp.youzifeile.com/en/reference/api) · [Server & Client Builds](https://chirp.youzifeile.com/en/development/building) · [`2027.1.1.B1-beta` Changelog](https://chirp.youzifeile.com/en/changelog/2027-01-01-b1-beta) |

---

## Compliance & Legal Notice

The complete compliance statement for this project is set out in [`COMPLIANCE.md`](./COMPLIANCE.md), covering:

- Project positioning and boundary: the author does not operate a public service, provide ongoing support, or receive revenue;
- Cryptography and export-control posture;
- Data protection by design (GDPR Article 25 alignment);
- Commercial cryptography status under PRC law, no-subsequent-involvement commitment, and prohibited uses;
- General disclaimer.

That document, together with [`LICENSE`](../LICENSE), forms the legal texts that should be read when using this project.

## 📈 Repository Activity & License

<div align="center">

<a href="https://star-history.com/#YouZiFeiLe/Chirp&Date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=YouZiFeiLe/Chirp&type=Date&theme=dark" />
    <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/svg?repos=YouZiFeiLe/Chirp&type=Date" />
    <img alt="Star History Chart" src="https://api.star-history.com/svg?repos=YouZiFeiLe/Chirp&type=Date" width="680" />
  </picture>
</a>

</div>

<p align="center">
  Original work in Chirp is licensed under the <a href="../LICENSE"><strong>GNU Affero General Public License v3.0 (AGPL-3.0-only)</strong></a>.<br>
  If Chirp helps you and your friends talk securely, consider leaving a ⭐ Star!
</p>
