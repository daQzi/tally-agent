<div align="center">

# Tally

**重要窗口，亮灯叫你 · 把电脑装进口袋。**

*一句话交代，跟到有结果——离开的时候不用盯，回来的时候正好接上；人在路上，也能从手机接着做。*

<p>
  <img src="https://img.shields.io/badge/version-v1.0.0-E8392B?style=flat-square" alt="Version v1.0.0" />
  <img src="https://img.shields.io/badge/license-MIT-1E2022?style=flat-square" alt="License MIT" />
  <img src="https://img.shields.io/badge/platforms-macOS%20%C2%B7%20Windows%20%C2%B7%20Android%20%C2%B7%20iOS%20%C2%B7%20Web-141515?style=flat-square" alt="Platforms" />
  <img src="https://img.shields.io/badge/i18n-10%20Languages-4A4E52?style=flat-square" alt="10 Languages" />
</p>

[English](README.md) · [官网](https://tally.code1024.cc) · [设计规范](DESIGN.md) · [跨端协议约定](shared/protocol/README.md) · [参与贡献](CONTRIBUTING.md) · [安全策略](SECURITY.md)

</div>

![Tally 产品设计总览 — 重要窗口亮灯叫你，把电脑装进口袋](assets/showcase/zh/01-hero.jpg)

---

## 窗口持续盯守 & 18 个开箱即用 Bot

演播室里，导播切到哪台摄像机，那盏红灯（**Tally Light**）才亮。Tally 采用**本地像素与关键词规则优先（零模型消耗）**、按需调用分析，只在真正命中条件或需要你确认时亮灯提醒；所有外发类能力坚持**「结果的最后一米留给你」**——消息只拟草稿、工单只整理格式，绝不越权自动提交（定义于 [`shared/bots/templates.json`](shared/bots/templates.json)，支持 Webhook 与在席防打扰路由）。

![Tally 18 个内置 Bot 矩阵](assets/showcase/zh/02-watch-bots.png)

---

## 编程协作 · 结束 ≠ 测试通过

原生接入 **Claude Code、Codex、Cursor、Antigravity、Gemini CLI、Cline、OpenCode、GitHub Copilot CLI、Kimi Code、Qwen Code** 等 19+ 编程工具及自定义 CLI。仅有退出信号时不误报成功，自动保留报错片段与上下文依据；**「停这条就停这条」**——关闭关注绝不会终止你正在运行的终端或 IDE。

![Tally 原生 Agent Hooks 与测试核验](assets/showcase/zh/03-coding-hooks.png)

---

## 听窗笔记 & 嵌入式 Pi 工作台

遵循源自 1960 年代演播室硬件的 **Brushed Reel** 读数条设计（[`DESIGN.md`](DESIGN.md)）：系统音频 + 麦克风双轨采集、离线 ONNX / 云端 Whisper 转写、声画关键帧自动关联与导出；搭配隔离执行的嵌入式 **Pi 工作台**（[`shared/pi`](shared/pi/README.md)，自带 Key 或本地 Ollama）、**SQLite FTS5** 混合全文检索（BM25 + 中文子串召回）、`~/.tally/skills` 本地技能与受宿主权限约束的 MCP 工具。

![Brushed Reel 听窗转写与嵌入式 Pi 工作台](assets/showcase/zh/04-listen-pi.png)

---

## 手机伴侣与单窗级跨端远控

**macOS（Universal `arm64 + x86_64`）** / **Windows（`x64`，支持锁屏与 UAC 后台服务）** ↔ **Android（`arm64-v8a`）** / **iOS & iPadOS（17+）** / **Web（`apps/web/`，WASM + PWA）**。手机端只显示选中的单个应用窗口并自适应竖屏布局，随时切换在盯窗口；由 `third_party/openuu` 提供 Rust **Iroh QUIC（BBRv3）** + **WebRTC P2P** + 局域网 mDNS + Tailscale 直连，并支持**桌面纯黑防窥幕布**、标准 `tally://connect` 加密配对与一键紧急中止。

![Tally 手机伴侣与单窗级跨端远控](assets/showcase/zh/05-mobile-remote.png)

<!-- 提示：推送到 GitHub 后，可将 assets/tally-mobile-demo.mp4 拖入 GitHub README 编辑器，替换为 user-attachments 链接即可在页面内直接播放。 -->
<p align="center">
  <a href="assets/tally-mobile-demo.mp4">
    <img src="assets/tally-poster.jpg" alt="Tally 手机远控实机演示封面" width="280" />
  </a>
</p>
<p align="center">
  <a href="assets/tally-mobile-demo.mp4">▶ 点击宣传图观看手机远控实机演示视频（MP4）</a>
</p>

---

## 开源底线、多语种与演进路线（Roadmap）

内置 `简体中文`、`繁體中文`、`English`、`日本語`、`한국어`、`Deutsch`、`Español`、`Français`、`Português (BR)`、`Русский` **10 语种系统跟随**，无任何授权限制、付费门槛、生产 IP 或私有密钥，以 **MIT 协议完全免费开源、社区共同维护**；`v1.0.0` 已验证五端工程底座，后续将面向**「一处入口 · 几件事并行 · 人机共驾」**继续演进。

![Tally 开源架构与产品演进路线图](assets/showcase/zh/06-craft-roadmap.png)

---

## 仓库目录结构

```text
Tally/
├── apps/
│   ├── macos/               # macOS Swift 6 + SwiftUI/AppKit 宿主（DingPin / DingPinCore）
│   ├── windows/             # Windows .NET 8 WPF + C++ 媒体宿主与 Inno Setup / NSIS 脚本
│   ├── android/             # Android Kotlin + Jetpack Compose + NDK 客户端
│   ├── ios/                 # iOS SwiftUI 客户端与 XcodeGen 工程生成脚本
│   └── web/                 # 浏览器 WebRTC/WASM 远控客户端与 PWA
├── assets/
│   ├── showcase/            # 中英文产品设计图册（zh/ 与 en/）
│   ├── tally-poster.jpg     # 手机远控实机宣传图
│   └── tally-mobile-demo.mp4# 手机远控实机演示视频
├── server/
│   └── coord/               # 可选自托管协调服务（FastAPI + Docker）
├── shared/
│   ├── bots/                # 预设 Bot 模板与规则规范
│   ├── brand/               # Brushed Reel 视觉规范与图标生成脚本
│   ├── i18n/                # 10 语种单一数据源 JSON（desktop + mobile）
│   ├── network/             # 默认网络端点模板（开源默认置空）与 Rust 读取钩子
│   ├── pi/                  # 桌面端嵌入式 Pi 运行时与本地模型夹具测试
│   └── protocol/            # 跨端信令、配对 URI 与控制协议约定
├── scripts/                 # Rust 核心编译、多语言生成、版本号同步与发版辅助脚本
├── third_party/
│   └── openuu/              # Rust QUIC / Iroh / WebRTC 传输引擎（openuu-core / openuu-web）
└── THIRD_PARTY_LICENSES/    # 第三方开源许可保留文件（参见 NOTICE）
```

---

## 自托管配置与编译期注入钩子

开源默认配置下，协调服务地址、中继节点、私有 CA 与网页端入口均为空值（`""`）；局域网发现、本地盯屏/听窗、Pi 对话与手动 IP / Tailscale 直连均可零依赖离线使用。

如需打包私有或自托管发行版，请使用编译期环境变量注入，切勿将真实密钥或私网地址写入 Git：

| 环境变量 | 作用范围 | 用途说明 |
|---|---|---|
| `TALLY_COORD_URL` | `openuu-core` | 自建协调服务地址（如 `https://coord.example.com`） |
| `TALLY_RELAY_URL` | `openuu-core` | 自建中继服务地址（支持逗号分隔多个） |
| `TALLY_RELAY_AUTH_TOKEN` | `openuu-core` | 私有中继鉴权 Bearer Token |
| `TALLY_CUSTOM_CA_PEM` | `openuu-core` | 自签根证书 / 私有 CA PEM 文件路径 |
| `TALLY_RELEASES_PAGE` / `TALLY_RELEASES_LIST_API` / `TALLY_LATEST_RELEASE_API` | `openuu-core` / 桌面端 | 覆盖默认 GitHub Releases 更新源（`daQzi/tally`） |
| `TALLY_WEB_GATEWAY` / `TALLY_WEB_CLIENT_URL` | `openuu-web` / 桌面端 | Web 客户端网关或分享链接基础 URL |
| `TALLY_SPARKLE_PUBLIC_KEY` / `TALLY_SU_FEED_URL` | `apps/macos/Scripts/bundle_app.sh` | Sparkle EdDSA 公钥与 `appcast.xml` 地址 |
| `TALLY_KEYSTORE_FILE` / `TALLY_KEYSTORE_PASSWORD` / `TALLY_KEY_ALIAS` / `TALLY_KEY_PASSWORD` | `apps/android` | Android Release APK 签名密钥配置 |

自托管协调服务的 Docker 部署说明见 [`server/coord/README.md`](server/coord/README.md) 与 [`server/coord/docker-compose.example.yml`](server/coord/docker-compose.example.yml)。

---

## 本地构建与测试

### 公共校验与传输核心

```bash
# 校验 10 语种词库、版本号与视觉规范
python3 scripts/sync_i18n.py --check
python3 scripts/sync_version.py --check
python3 scripts/sync_brushed_reel.py --check

# 运行 Pi 运行时测试
cd shared/pi && npm ci --ignore-scripts --no-audit --no-fund && npm test

# 运行 Rust 传输核心单测 & Web WASM 编译检查
cargo test --manifest-path third_party/openuu/Cargo.toml -p openuu-core
cargo check --manifest-path third_party/openuu/crates/openuu-web/Cargo.toml --target wasm32-unknown-unknown

# 运行 Web 输入法单测
node --test apps/web/tests/ime-input.test.mjs

# 运行协调服务单元测试（Python 3.11+）
python3 -m unittest discover -s server/coord -p 'test_*.py' -v
```

### macOS（`macOS 15.2+`，Universal `arm64 + x86_64`）

```bash
./scripts/build_transport_core.sh --macos-universal
cd apps/macos
./Scripts/run_tests.sh
./Scripts/bundle_app.sh --release
```

### Windows（`x64`，`.NET 8 SDK` + MSVC）

```powershell
.\apps\windows\scripts\build.ps1 -Configuration Release -Runtime win-x64
```

可选使用 `apps/windows/installer/Tally.iss`（Inno Setup 6）或 `apps/windows/installer/Tally.nsi`（NSIS）打包安装程序。

### Android（`arm64-v8a`，`JDK 17` + `NDK 28.2.13676358`）

```bash
./scripts/build_transport_core.sh --android
cd apps/android
./gradlew testDebugUnitTest assembleDebug --no-daemon
```

### iOS（`Xcode` + `Swift 6`，`iOS 17+`）

```bash
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
./apps/ios/scripts/build_ios.sh --simulator
./apps/ios/scripts/build_ios.sh --unsigned-ipa
```

### Web 客户端（`apps/web/`，WASM + PWA）

```bash
./scripts/build_web_client.sh
```

---

## 开源协议

本项目基于 [MIT License](LICENSE) 完全免费开源，无商业收费或授权限制，由开源社区共同维护。第三方依赖版权与许可声明保留于 [`NOTICE`](NOTICE) 与 [`THIRD_PARTY_LICENSES/`](THIRD_PARTY_LICENSES/)。
