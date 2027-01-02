<div align="center">

<a href="https://chirp.youzifeile.com">
  <img src="Client/apple/macOS/Assets.xcassets/AppIcon.appiconset/icon_256x256.png" alt="Chirp V6 海盐海鸥图标" width="84" height="84">
</a>

# Chirp · V6

**为你的声音加上一把锁 · 自托管全链路后量子端到端加密（PQC E2EE）与可否认性语音房间**

<p>
  <strong>简体中文</strong>
  &nbsp;|&nbsp;
  <a href="docs/README.en.md"><strong>English</strong></a>
</p>

<p>
  <a href="https://github.com/YouZiFeiLe/Chirp/releases"><img src="https://img.shields.io/github/v/release/YouZiFeiLe/Chirp?display_name=tag&style=for-the-badge&color=095EB5&label=Release" alt="Latest Release"></a>
  <a href="https://github.com/YouZiFeiLe/Chirp/stargazers"><img src="https://img.shields.io/github/stars/YouZiFeiLe/Chirp?style=for-the-badge&color=1559AC&label=Stars" alt="GitHub Stars"></a>
  <a href="https://github.com/YouZiFeiLe/Chirp/commits/main"><img src="https://img.shields.io/github/last-commit/YouZiFeiLe/Chirp?style=for-the-badge&color=086787&label=Last%20Commit" alt="Last Commit"></a>
  <a href="https://hub.docker.com/r/youzifeile/chirp-server"><img src="https://img.shields.io/docker/pulls/youzifeile/chirp-server?style=for-the-badge&logo=docker&logoColor=white&color=2496ED&label=Docker%20Pulls" alt="Docker Pulls"></a>
  <a href="https://github.com/YouZiFeiLe/Chirp/issues"><img src="https://img.shields.io/github/issues/YouZiFeiLe/Chirp?style=for-the-badge&color=d97706&label=Issues" alt="Open Issues"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-AGPL--3.0--only-B0233F?style=for-the-badge" alt="AGPL-3.0-only"></a>
</p>

<p>
  <a href="Client/apple/"><img src="https://img.shields.io/badge/macOS_27+-Apple_Silicon-12243B?style=flat-square&logo=apple&logoColor=white" alt="macOS Client"></a>
  <a href="Client/apple/"><img src="https://img.shields.io/badge/iOS_27+-arm64-1E3A5F?style=flat-square&logo=apple&logoColor=white" alt="iOS Client"></a>
  <a href="Client/android/"><img src="https://img.shields.io/badge/Android_15+-Jetpack_Compose-165F7A?style=flat-square&logo=android&logoColor=white" alt="Android Client"></a>
  <a href="Client/windows/"><img src="https://img.shields.io/badge/Windows_10_1809%2B_%2F_11-WinUI_3_%2B_Go-0078D4?style=flat-square&logo=windows11&logoColor=white" alt="Windows Client"></a>
  <a href="Client/apple/MLS/native/"><img src="https://img.shields.io/badge/Crypto-ML--KEM--1024_%C2%B7_ML--DSA--87_%C2%B7_OpenMLS_0x0022-095EB5?style=flat-square&logo=rust&logoColor=white" alt="Post-Quantum Rust Core"></a>
  <a href="verification/mls/"><img src="https://img.shields.io/badge/Verification-Kani_%C2%B7_TLA%2B_%C2%B7_TLC-0F766E?style=flat-square" alt="Formal Verification"></a>
  <a href="https://chirp.youzifeile.com"><img src="https://img.shields.io/badge/Docs-chirp.youzifeile.com-10634D?style=flat-square&logo=vitepress&logoColor=white" alt="Documentation"></a>
</p>

<p>
  <a href="https://getchirp.youzifeile.com/"><strong>📦 下载客户端</strong></a>
  &nbsp;·&nbsp;
  <a href="https://chirp.youzifeile.com/hosting/"><strong>🚀 部署自己的服务器</strong></a>
  &nbsp;·&nbsp;
  <a href="https://chirp.youzifeile.com/guide/first-call"><strong>🎙️ 用户使用说明</strong></a>
  <br>
  <a href="https://chirp.youzifeile.com/changelog/2027-01-01-b1-beta"><strong>📋 Beta 更新日志</strong></a>
  &nbsp;·&nbsp;
  <a href="https://chirp.youzifeile.com/reference/e2ee-v6"><strong>🔐 V6 后量子加密</strong></a>
  &nbsp;·&nbsp;
  <a href="https://chirp.youzifeile.com/reference/deniability"><strong>🎭 可否认性设计</strong></a>
  &nbsp;·&nbsp;
  <a href="https://chirp.youzifeile.com/reference/formal-verification"><strong>✅ 形式化验证</strong></a>
</p>

<picture>
  <source media="(max-width: 600px)" srcset="Client/Branding/chirp-cover-mobile.webp">
  <img src="Client/Branding/chirp-cover.webp" alt="Chirp V6 海盐与海岸主题封面，海鸥掠过波光粼粼的海面，macOS 端展示「海边小屋」六人语音通话与聊天消息，iOS 端展示房间列表" width="1500">
</picture>

<sub>Chirp V6「海盐 Salt / 海岸 Coast」macOS 与 iOS 客户端界面实景</sub>

</div>

---

> **合规与法律声明**
>
> 本项目以技术分享为目的，作者不运营任何公开通信服务、不提供持续技术支持、不获取收入或对价。使用本项目前，请阅读 [`COMPLIANCE.md`](docs/COMPLIANCE.md)，其中包含项目定位、密码学出口管制、GDPR 对接说明及中国法下的使用边界。使用、复制、分发或部署本项目，即表示你已阅读并理解该文件全部内容。

## 🎉 V6 正式进入 Beta：`2027.1.1.B1-beta`

Chirp V6 现已发布首个正式 Beta 版本（[`2027.1.1.B1-beta`](https://github.com/YouZiFeiLe/Chirp/releases/tag/2027.1.1.B1-beta)，客户端 `2027.1.1` 构建号 `1`），同步提供**四端预编译安装包**与**预构建服务端镜像**，已经可以正式投入日常语音开黑与私密交流：

- **开箱即用**：前往 **[官方下载页](https://getchirp.youzifeile.com/)** 或 [GitHub Releases](https://github.com/YouZiFeiLe/Chirp/releases/tag/2027.1.1.B1-beta) 直接获取 macOS、Windows、Android 与 iOS/iPadOS 安装包；服务端使用 `youzifeile/chirp-server:2027.1.1.B1-beta` 与 `livekit/livekit-server:v1.14.1` 即可快速拉起。
- **更克制的升级节奏**：告别 Alpha 阶段高频破坏性重构，从 `2027.1.1.B1-beta` 起将尽可能降低破坏性更新频率，方便你和朋友按自己的节奏平滑升级（Beta 期间如遇协议或存储格式调整，仍会在对应发布说明中提前标注）。
- **本版核心落点**：媒体传输层接入 **WebRTC DTLS 1.3 混合后量子 `X25519MLKEM768`**；四端全面焕新 **海盐 Salt / 海岸 Coast** 界面；落地 `chirp-room-security-v1` 房间安全配置、`chirp-voice-tree-v2` 60 秒无缝换钥、全平台自助删除账号与本机内置更新检查。详情见 [Beta 更新日志](https://chirp.youzifeile.com/changelog/2027-01-01-b1-beta) 与 [客户端界面图集](https://chirp.youzifeile.com/guide/gallery)。

## 👋 开发者的话 & 项目初衷

> 我开发 **Chirp** 的初衷，其实是想替代掉自己一直在使用的 TeamSpeak。
>
> 并不是说 TeamSpeak 不够好——相反，TS 的音质和降噪表现确实非常出色；但它最大的痛点是没有**端到端加密（E2EE）**，而且代码并不开源。于是乎便有了 **Chirp**：我尽全力维持了同样高水准的音质和降噪体验，并在保证加密安全性的前提下，尽可能降低自托管部署难度、打磨日常使用的易用性。
>
> 从 V5 破坏性重构至 **V6**，我把整套传输与端到端加密彻底切换到了 **NIST 标准化后量子密码（ML-KEM-1024 + ML-DSA-87 + OpenMLS `0x0022`）**，加上**每 60 秒全组自动重建 × 每帧二叉树语音棘轮**与**消息来源可否认性设计**，同时换上了全新的 **「海盐 Salt v1.0.1」** 界面。它不像 Element 那样堆砌大量花哨却沉重的功能，但它足以让你和身边的朋友放心地待在同一个语音房里，不再为「通话安不安全」而烦恼。
>
> 音质与媒体转发由独立部署的 **LiveKit** 负责，同时各端统一接入了深度学习开源降噪算法 **RNNoise**（Windows 端还引入了 **Sonora AEC3 + AGC2** 软件回声消除与增益），我自己实际开黑用下来的音质和降噪效果都很不错。
>
> **还好有 Astra 大人，再加上 AI 的协助，我终于能够凭一己之力把服务端、共享 Rust 后量子核心和全部原生客户端都完整搓了出来。** 如果你在使用中发现了 Bug 或体验不够顺手的地方，烦请随手提一个 [Issue](https://github.com/YouZiFeiLe/Chirp/issues)。疑似安全漏洞请按[安全策略](.github/SECURITY.md)私下报告。
>
> 一个人精力实在有限，哪怕有 AI 协助，独自同时维护一套 Go 后端、Rust 密码学核心和多个平台的原生客户端还是非常吃力。这个项目肯定还有很多不够完美的地方，如果你有任何建议、想法或者优化思路，非常欢迎提出，也十分欢迎直接提交 PR 一起完善它！

本地开发、测试与提交 PR 的步骤见[贡献指南](.github/CONTRIBUTING.md)。

[客户端隐私政策与联系方式](PRIVACY.md) · [官方 Apple 客户端分发说明](APP_STORE_DISTRIBUTION.md)

---

## 🔐 E2EE 与后量子隧道

Alice 和 Bob 加入同一房间后，两人的设备会通过 **OpenMLS `0x0022`** 分别派生聊天与语音密钥。**无论是 Chirp 服务端还是 LiveKit SFU，从始至终都只搬运密文、不持有任何房间密钥。**

![Alice 和 Bob 的设备各自与 Chirp 服务端建立后量子隧道，传输信令和聊天密文。加密语音帧单独经 LiveKit 转发。](Client/Branding/chirp-encryption.svg)

- **聊天与信令（青色）**：每台设备通过 `WSS /v6/tunnel` 与 Chirp 服务端建立独立的后量子 TLS 1.3 内层隧道。服务端负责投递房间信令，但聊天正文与附件在穿越服务端时始终保持端到端密文形态，直到抵达接收方设备本地才会解开。
- **实时语音（金色）**：Alice 的设备按每帧独立密钥用 AES-256-GCM 封装每一帧 Opus 音频，再经 LiveKit 通过 WebRTC（`7882/UDP`）转发给房间成员。两端均支持时，媒体传输层还会优先协商 **DTLS 1.3 与混合后量子密钥交换 `X25519MLKEM768`**，在逐帧端到端语音加密之外再叠加一层传输层后量子防线。

---

## ✨ V6 核心技术特性

| 能力维度 | V6 架构与密码学实现 | 深入文档 |
| :--- | :--- | :--- |
| **全链路后量子密码** | 外层 `WSS /v6/tunnel` 内嵌零降级 **ML-KEM-1024 + ML-DSA-87 + AES-256-GCM TLS 1.3** 隧道、HTTP/2 与确定性 CBOR；离线站点根（`.chirproot`）、COSE_Sign1 设备证书链（≤8 层）、房内四包承诺-揭示 `ML-KEM-1024` PQ-SAS、两两 `pqKK` 与 **OpenMLS `0x0022`** 全链路无经典降级，并在 WebRTC 媒体层叠加 **DTLS 1.3 `X25519MLKEM768`** | [系统架构与隧道](https://chirp.youzifeile.com/reference/architecture) · [站点 PKI](https://chirp.youzifeile.com/reference/identity-and-pki) |
| **60 秒无缝换钥 × 16 层二叉树语音棘轮** | 遵循 `chirp-voice-tree-v2`：哪怕房间成员纹丝不动，也每 **60 秒**自动重建 OpenMLS 群组——提前约 12 秒在后台预建下一轮、首份发言许可随 `switch` 捎带交付，正常换钥零断音（120 秒硬截止，减员或吊销 **0 ms** 立即止付）；单轮内每位发言者使用 **65,536 槽 16 层二叉树**（内存仅驻留 ≤17 个前沿节点）逐帧派生并原地清零 AES-256-GCM 叶钥，兼顾 32 槽 / 500 ms 乱序容忍与 37 字节 `audio_boxes` 静音清理 | [V6 后量子 E2EE](https://chirp.youzifeile.com/reference/e2ee-v6) |
| **密码学消息来源可否认性** | 长期 `ML-DSA-87` 私钥绝不签发聊天、语音、登录或管理确认；每轮 OpenMLS 叶钥临时生成且不绑定长期证书；群聊基于 `pqKK` 为每位接收人计算独立对称 **`HMAC-SHA384`**，并内置 3 人边界测试与 **10 人离线可否认性模拟**（`TestRoomDeniabilitySimulation`） | [可否认性设计](https://chirp.youzifeile.com/reference/deniability) |
| **共享加密核心形式化验证** | 围绕四端共用的 Rust 加密核心（`chirp-mls-native`）推进分批次形式化验证：以 **Kani**（`#[cfg(kani)]` 直证生产代码，绝不进入发布构建）+ **TLA+/TLC** 有限模型检测 + 共享 JSON 轨迹回放与 `--mutations` 变异检查构建闭环；第一批次（阶段 1–4）已完成修复加固并由开发者复核签收，通过 **42 个 Kani 入口**、**234 个可达见证**、**11 组 TLC 配置**（1,962,901 去重状态）、**87 项 Rust 回放**（131 项单测）、**14 项自测**与 **3 项自动变异检查**，拦下并修复 4 处边界时序与提交缺陷及 2 处清理顺序问题；第二批次（阶段 5）已拆解 15 项任务，规划覆盖群聊链、`pqKK`/`SAS`（ProVerif）与 C-FFI（Miri） | [核心形式化验证](https://chirp.youzifeile.com/reference/formal-verification) · [`verification/mls/`](verification/mls/) |
| **极小公网暴露、Room Security v1 与原生治理** | 彻底移除 Passkeys、独立 `authorization.db` 与公网 Web 管理台（外层 `/rtc`、`/admin` 固定返回 `404`）；单库 SQLite **`schema 102`**（目标 `3.54.1`），落地 `chirp-room-security-v1` 首包锁、有界 `CBOR-seq` 授权目录、资格自动准入与房内加密核验回报，支持全平台自助删除账号（`409 LAST_ADMIN` 保护 + CBOR `null` `0xf6`）；服务端运行在无 Shell `scratch` 非特权只读容器（`65532:65532`、`logging: { driver: none }` + 7 日 JSONL），全部治理收归应用内 **HTTP 428 二次确认空间管理** | [应用内空间管理](https://chirp.youzifeile.com/hosting/admin-console) · [安全评估](https://chirp.youzifeile.com/reference/security-audit) |
| **四端原生 + 海盐 / 海岸设计** | Apple（macOS / iOS / iPadOS `27+`）、Android（`15+` Jetpack Compose M3）与 Windows（Win10 `1809+` / Win11 `x64`，`.NET 11` WinUI 3 + Go IPC）共用同一份 **Rust `1.101.0`** 核心（`CHIRP_FRAME_ABI = 2`，调用未修改上游 `openmls`）、**海盐 Salt / 海岸 Coast** 视觉体系与本机内置更新检查 | [海盐设计与共享内核](https://chirp.youzifeile.com/clients/shared-and-design) · [实机界面图集](https://chirp.youzifeile.com/guide/gallery) |

---

## ✅ 共享加密核心形式化验证

为了给四端共用的 Rust 共享加密核心（[`chirp-mls-native`](Client/apple/MLS/native/Cargo.toml)）补上数学与机械层面的防线，Chirp 正在推进分批次的**形式化验证**工作。所有证明代码、TLA+ 状态机、共享轨迹与一键复验脚本均已公开收录在本仓库中，完整方法、验证边界与详细数据见 **[核心形式化验证文档](https://chirp.youzifeile.com/reference/formal-verification)**。

- **三层闭环验证**：以 **Kani**（CBMC / CaDiCaL / Z3）直接验证生产 Rust 函数（全部证明模块仅由 `#[cfg(kani)]` 编入，绝不复制副本、绝不进入正式发布构建），以 **TLA+ / TLC** 穷举异步乱序与读写锁交错状态，再通过 **共享 JSON 轨迹回放**、内建 `--mutations` 自动变异检查与反向对照实验确保模型与真实 Rust / C-FFI 实现逐拍对齐。
- **第一批次（阶段 1–4）已完成修复加固、本机复验，并由开发者 / 协议维护者复核签收**：覆盖核验报告序号与修订冲突（`K1`/`R1`）、一次性票据与许可时限（`P1`）、16 层语音密钥树防重放与提交前复查（`V1`/`V2`）、原子换轮与五检查点交付回执（`A1`/`A2`）。共通过 **42 个 Kani 证明入口**、**234 个可达见证**（14,288 / 14,395 项底层检查通过，0 项项目断言不可达）、**11 组 TLC 有限模型配置**（共生成 **26,006,419** 个状态，独立累计 **1,962,901 个去重状态**与 **124 个路径见证**）、**87 项共享 Rust 回放**（全库 **131 项** Rust 单测通过）、**14 项验收脚本自测**与 **3 项 `--mutations` 自动变异检查**；共真实拦下并修复了 **4 处边界时序与提交缺陷**（最终采样失格时语音接收树提前消费叶钥 `Receipt::check_receive_commit`、普通续租意外延长已在途的上一轮语音回执 `Receipt::for_delivery`、回执签发后许可先缩短再续租恢复有效期并新增不改 C ABI 的 32 槽 `ReceiptHistory`、短许可在最后采样被拒却提前提交音频与接收树进度 `Session::finish_permit` 暂存提交），另修正 **2 处清理顺序**（旧授权到期优先关闭会话、报告与音频状态末序号封装失败立即清零发送密钥），线协议、C ABI 与既有向量均保持不变。
- **第二批次（阶段 5）已完成任务拆解，待实施**：以加固签收后的第一批次为基线，规划 6 条主线 15 项任务（`5.01–5.15`），将验证范围扩展至全量密钥用途隔离、群聊消息链与 16 KiB 封包边界、`pqKK` 与短码 `SAS` 的 **ProVerif** 协议证明、身份状态与后量子 TLS 1.3 隧道、v2 `.chirpkey`/`.chirproot` 恢复文件，以及 60 个控制操作与 C-FFI 边界的 **Miri** 内存安全检查。

> [!NOTE]
> **透明与边界说明**：第一批次已由开发者 / 协议维护者完成复核与签收，但开发者签收、有限模型与有界证明均不能替代独立第三方商业安全审计；完整信任假设与未覆盖边界见[证明边界说明](https://chirp.youzifeile.com/reference/formal-verification#boundaries)。

### 仓库内的形式化验证文件

| 验证层 | 仓库路径 | 主要内容 |
| :--- | :--- | :--- |
| **TLA+ 模型、共享轨迹与验收脚本** | [`verification/mls/`](verification/mls/) | [`Permit.tla`](verification/mls/Permit.tla)、[`Delivery.tla`](verification/mls/Delivery.tla)、[`Targets.tla`](verification/mls/Targets.tla)、[`Switch.tla`](verification/mls/Switch.tla)、[`Handoff.tla`](verification/mls/Handoff.tla) 及 11 组 `.cfg` 配置；抽象集合规格 [`ratchet.rs`](verification/mls/ratchet.rs)；共享轨迹 `*-traces.json`；一键复验与 `--mutations` 变异脚本 [`verify.py`](verification/mls/verify.py)、14 项自测 [`test-verify.py`](verification/mls/test-verify.py)、独立 CBMC 2 槽诊断 [`diagnostics/cbmc-slot.c`](verification/mls/diagnostics/cbmc-slot.c) 及 [`.gitattributes`](.gitattributes) LF 换行固化 |
| **Kani 证明模块（`#[cfg(kani)]`）** | [`Client/apple/MLS/native/src/`](Client/apple/MLS/native/src/) | [`reports/proofs.rs`](Client/apple/MLS/native/src/reports/proofs.rs)、[`reports/ledger/proofs.rs`](Client/apple/MLS/native/src/reports/ledger/proofs.rs)、[`reports/rotation/proofs.rs`](Client/apple/MLS/native/src/reports/rotation/proofs.rs)、[`voice/session/proofs.rs`](Client/apple/MLS/native/src/voice/session/proofs.rs)、[`voice/tree/proofs.rs`](Client/apple/MLS/native/src/voice/tree/proofs.rs)、[`voice/progress/proofs.rs`](Client/apple/MLS/native/src/voice/progress/proofs.rs) |
| **共享轨迹 Rust / C-FFI 回放测试** | [`Client/apple/MLS/native/src/`](Client/apple/MLS/native/src/) | [`permit_replay.rs`](Client/apple/MLS/native/src/voice/session/tests/permit_replay.rs)、[`delivery_replay.rs`](Client/apple/MLS/native/src/voice/session/tests/delivery_replay.rs)、[`handoff_replay.rs`](Client/apple/MLS/native/src/voice/session/tests/handoff_replay.rs)、[`switch_replay.rs`](Client/apple/MLS/native/src/room/tests/report_rounds/switch_replay.rs)、[`rollover.rs`](Client/apple/MLS/native/src/reports/ledger/rollover.rs) |

### 本机一键复验（macOS / Linux）

无需账号、服务端或私钥，可在公开源码上从零独立复跑第一批次全部证明、模型检测、回放测试与 3 项 V1 变异对照（`--setup` 会按固定 SHA-256 下载并校验 Kani `0.69.0`、TLC `v1.8.0` 与 Z3 `4.15.4` 至 `.build/verification-mls/`；`--mutations` 为日常回归可选项；[`.gitattributes`](.gitattributes) 已固定全部 84 份验证输入为 LF 以确保跨平台 SHA-256 一致；需要 Python 3.8+、Rust `1.101.0`、本机 C 工具链与 Java，详细环境与最新指纹见[本机复验指南](https://chirp.youzifeile.com/reference/formal-verification#reproduce)）：

```sh
python3 verification/mls/verify.py --setup --mutations
python3 -B verification/mls/test-verify.py -v
```

---

## 🚀 下载客户端与部署服务器

> [!CAUTION]
> **升级与兼容性提示**
> - **从 V5（`schema 100`）或早期 V6 Alpha（`schema 101`）升级**：无就地升级路径。请保留并隔离旧数据，在全新目录、新卷与独立站点地址上纯净部署 `2027.1.1.B1-beta`，所有成员使用 V6 Beta 客户端重新注册并核验设备。
> - **从 2026-12-24 源码预览版（`2026.12.24.B1-alpha`，`schema 102`）升级**：请先阅读[升级、备份与迁移指南](https://chirp.youzifeile.com/hosting/maintenance)（先备份 → 同步升级服务端与 LiveKit `v1.14.1` → 更新客户端），并留意 Android `versionCode` 由 `51` 调整为 `7` 可能触发的降级拦截。

### 获取客户端（`2027.1.1` 构建号 `1`）

想直接加入朋友的站点，前往 **[Chirp 官方下载页](https://getchirp.youzifeile.com/)** 或 [GitHub Releases](https://github.com/YouZiFeiLe/Chirp/releases/tag/2027.1.1.B1-beta) 下载对应安装包，安装校验步骤见[安装与更新指南](https://chirp.youzifeile.com/guide/clients)：

| 平台 | 系统要求 | 核心实现与依赖 | 分发形式与说明 |
| :--- | :--- | :--- | :--- |
| **Apple**（[`Client/apple/`](Client/apple/)） | macOS / iOS / iPadOS `27.0+`（Mac 仅 Apple 芯片） | Swift 6 + 5 份 LiveKit Swift `2.21.0` 补丁 + WebRTC `150.7871.10` + `ChirpVoiceReceiver.mm` + RNNoise `0.2` | macOS 提供 DMG 安装包（官网直装版支持内置更新检查）；iOS / iPadOS 下载页为未签名 IPA，需经商店、Ad Hoc 或自行签名安装 |
| **Android**（[`Client/android/`](Client/android/)） | Android `15+`（API `35–37`，Release 仅 `arm64-v8a`） | Jetpack Compose M3 + `libchirp_mls.so` + LiveKit Android `2.32.0` + WebRTC `150.7871.10` + Core-Telecom | 签名 APK（`versionCode: 7`，可用 `apksigner` 核对签名指纹），内置本机更新检查 |
| **Windows**（[`Client/windows/`](Client/windows/)） | Windows 10 `1809 (17763)+`（含 LTSC 2019）/ Win11 `x64` | `.NET 11` WinUI 3 + `Chirp.Protocol.exe` + `chirp_mls_native.dll` + LiveKit Go `2.20.1` / Pion DTLS `4.0.4` + Sonora AEC3/AGC2 + RNNoise + Inno Setup 7 | 自包含 EXE 安装程序（未内嵌代码签名，运行前请按文档核对 SHA-256），支持自定义安装目录与内置更新检查 |

### 部署服务端（Linux `x86_64` · Docker Compose `≥ 2.23.1`）

服务端基于 **Go `1.27.5`** 构建，预构建镜像为 `youzifeile/chirp-server:2027.1.1.B1-beta`（配套 `livekit/livekit-server:v1.14.1`）。公网仅需开放 **`443/TCP`**（HTTPS / WSS `/v6/tunnel` / 1 MiB 附件分块，使用 HTTP-01 自动签发证书时另开 `80/TCP`）与双向 **`7882/UDP`**（LiveKit 加密语音直连）。

- **预构建镜像快速部署（推荐）**：按根目录 [`compose.yaml`](compose.yaml) 配好 `.env` 后执行：
  ```sh
  sh deploy/start.sh
  ```
- **从源码构建部署**：使用 [`deploy/compose.yaml`](deploy/compose.yaml) 并在 `deploy/` 目录执行 `sh start.sh`（或按手工部署文档在离线介质上执行 `chirp init`）。
- **首次建站必做**：空站点自动初始化完成后，请**立即下载、核对 SHA-256 并分开离线妥善保存** `root-backup/server-root.chirproot` 与 `root-backup/root-password.txt`，确认无误后**删除服务器上的 `root-backup/`**。
- **引导首位管理员**：执行 `docker compose exec app chirp invite` 生成邀请码 → 在客户端完成注册并回读校验 `.chirpkey` → 回到服务器执行 `docker compose exec app chirp admin bootstrap --request <64位申请编号>`，核对 96 位指纹后批准 → 回到原设备激活进入「空间管理」。后续每年在线证书续期流程见[每年更换在线证书](https://chirp.youzifeile.com/hosting/renewal)，完整步骤见 [V6 部署指南](deploy/README.md) 与 [在线部署手册](https://chirp.youzifeile.com/hosting/)。

---

## 📚 官方知识库（106 篇双语文档 · 25+ 交互式图解）

无论是第一次受邀加入语音房，还是自己从零搭站、排查错误码、查阅后量子密码公式与源码构建流程，都可以直接在知识库里按图索骥；也可以直接复制首页的 **[AI 助手提示词](https://chirp.youzifeile.com/#ask-ai)** 或让联网 AI 读取 **[`llms.txt`](https://chirp.youzifeile.com/llms.txt)** 帮你精准查文档：

- 📖 **中文知识库**：**[https://chirp.youzifeile.com](https://chirp.youzifeile.com)**
- 📖 **English Docs**：**[https://chirp.youzifeile.com/en/](https://chirp.youzifeile.com/en/)**

| 想做什么？ | 推荐直达页面 |
| :--- | :--- |
| 🎙️ **加入朋友的服务器** | [第一次通话](https://chirp.youzifeile.com/guide/first-call) · [安装与更新](https://chirp.youzifeile.com/guide/clients) · [实机界面图集](https://chirp.youzifeile.com/guide/gallery) · [换设备、恢复与注销](https://chirp.youzifeile.com/guide/devices) |
| 🖥️ **部署与维护自己的站点** | [用 Docker 快速部署](https://chirp.youzifeile.com/hosting/) · [审批、房间与维护](https://chirp.youzifeile.com/hosting/admin-console) · [每年更换在线证书](https://chirp.youzifeile.com/hosting/renewal) · [升级、备份与迁移](https://chirp.youzifeile.com/hosting/maintenance) |
| 🔐 **审阅后量子架构与安全** | [V6 后量子端到端加密](https://chirp.youzifeile.com/reference/e2ee-v6) · [可否认性设计](https://chirp.youzifeile.com/reference/deniability) · [核心形式化验证](https://chirp.youzifeile.com/reference/formal-verification) · [系统架构与隧道](https://chirp.youzifeile.com/reference/architecture) · [安全评估报告](https://chirp.youzifeile.com/reference/security-audit) |
| 🛠️ **排错、查接口与源码构建** | [全端错误码检索](https://chirp.youzifeile.com/reference/error-codes) · [让 AI 帮我查](https://chirp.youzifeile.com/#ask-ai) · [V6 接口与原生 ABI](https://chirp.youzifeile.com/reference/api) · [服务端与客户端构建](https://chirp.youzifeile.com/development/building) · [`2027.1.1.B1-beta` 更新日志](https://chirp.youzifeile.com/changelog/2027-01-01-b1-beta) |

---

## 合规与法律声明

本项目的完整合规声明见 [`COMPLIANCE.md`](docs/COMPLIANCE.md)，包括：

- 项目定位与边界：作者不运营公开服务、不提供持续支持、不获取收入；
- 密码学与出口管制立场；
- 数据保护设计（GDPR 第 25 条对接）说明；
- 中国法律框架下的商用密码定位、不提供后续介入承诺及禁止性使用条款；
- 一般免责声明。

该文件与 [`LICENSE`](./LICENSE) 一并构成使用本项目时应阅读的法律文本。

## 📈 仓库动态与开源协议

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
  Chirp 的原创内容采用 <a href="LICENSE"><strong>GNU Affero General Public License v3.0（AGPL-3.0-only）</strong></a> 开源许可。<br>
  如果这个项目对你和朋友有帮助，欢迎点亮右上角的 ⭐ Star！
</p>
