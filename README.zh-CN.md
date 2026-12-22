<div align="center">

# Tally

**重要窗口，亮灯叫你 · 把电脑装进口袋。**

*以产品优先的单仓架构拆分为两个轻量原生产品：**Tally Agent**（19+ Coding Agent 原生 Hook 提醒与四端低延迟远控）与 **Tally Meeting**（100% 免费 PC 双端会议总结与实时解答）。*

<p>
  <img src="https://img.shields.io/badge/version-v2.0.0-E8392B?style=flat-square" alt="Version v2.0.0" />
  <img src="https://img.shields.io/badge/license-Apache%202.0-1E2022?style=flat-square" alt="License Apache 2.0" />
  <img src="https://img.shields.io/badge/platforms-macOS%20%C2%B7%20Windows%20%C2%B7%20Android%20%C2%B7%20iOS-141515?style=flat-square" alt="Platforms" />
  <img src="https://img.shields.io/badge/i18n-10%20Languages-4A4E52?style=flat-square" alt="10 Languages" />
</p>

[English](README.md) · [项目主页](https://tally.code1024.cc) · [参与贡献](CONTRIBUTING.md) · [安全策略](SECURITY.md) · [微信交流](#微信交流)

</div>

![Tally 产品设计总览 — 重要窗口亮灯叫你，把电脑装进口袋](assets/showcase/zh/01-hero.jpg)

---

## v2.0.0 双产品矩阵

| 产品 | 支持平台 | 核心能力 | 权益说明 |
| --- | --- | --- | --- |
| **Tally Agent** | macOS · Windows · Android · iOS | 19+ Coding Agent 原生 Hook 提醒、悬浮胶囊、一键跳回原窗、语音转草稿回复、局域网 / P2P / Tailscale / 托管中继远控 | Free（直连 + 1 台主机）/ Pro（4 台主机 + 托管中继） |
| **Tally Meeting** | macOS · Windows | 系统声音 + 麦克风双轨采集、离线语音转写、会议总结与实时解答、防共享屏幕隐身、零传输核心与零 Node 运行时依赖 | **100% 免费**（共用 Tally 账号，不占用远控主机配额） |

---

## Tally Agent · 编程协作与原生 Hook 提醒

原生接入 **Claude Code、Codex、Cursor、Antigravity、Gemini CLI、Cline、OpenCode、GitHub Copilot CLI、Kimi Code、Qwen Code** 等 19+ 编程工具及自定义 CLI。仅有退出信号时不误报成功，自动保留报错片段与上下文依据，通过悬浮胶囊提醒并支持一键跳回原窗口。

Mac 和 Windows 首次启动 Tally Agent 时会自动检测本机工具、合并事件配置。以后安装了新工具，重启即可补齐；手动卸载的集成会跳过。在「设置 → Agent 原生集成」可检查授权、最近收到事件的时间，以及外部推送渠道（Bark、飞书、企微、Telegram、ntfy、Webhook）。

![Tally 编程助手联动与测试核验](assets/showcase/zh/03-coding-hooks.png)

---

## Tally Agent · 手机伴侣与低延迟远控

支持 **macOS**、**Windows**（含锁屏与管理员界面 SYSTEM 后台服务）↔ **Android**、**iOS / iPadOS**。支持局域网自动发现、跨网加密 P2P 直连、Tailscale 直连与可选 Pro 托管中继，配备**电脑纯黑防窥幕布**、扫码配对、链路检测与按住说话转草稿回复。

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

## Tally Meeting · 免费会议总结与实时解答

独立轻量的 **macOS** 与 **Windows** 桌面应用，彻底移除远控传输核心与 Node.js 运行时依赖：系统声音 + 麦克风双轨采集、端侧离线转写（macOS Apple Speech / Windows Sherpa-ONNX）、自动生成结构化纪要与待办、边听边给可直接口播的回答要点，并支持共享屏幕时自动隐身本窗口。

![Tally 音画同步听窗笔记与本地知识库](assets/showcase/zh/04-listen-notes.png)

---

## 开源底线、多语种与演进路线

内置 `简体中文`、`繁體中文`、`English`、`日本語`、`한국어`、`Deutsch`、`Español`、`Français`、`Português (BR)`、`Русский` **10 语种系统跟随**，严格 Pin 公网 CA TLS，零硬编码私有密钥，采用 **Apache-2.0 协议开源**。

![Tally 开源架构与产品演进路线图](assets/showcase/zh/06-craft-roadmap.png)

---

## 仓库目录结构

```text
Tally/
├── packages/
│   ├── tally-shared-apple/     # 跨产品 Apple 共享 SwiftPM 包（TallySharedCore + TallySharedUI）
│   └── tally-shared-windows/   # 跨产品 Windows 共享 .NET 8 WPF 类库（Tally.Shared）
├── products/
│   ├── tally-agent/            # Tally Agent（四端：macos、windows、android、ios）
│   └── tally-meeting/          # Tally Meeting（免费 PC 双端：macos、windows）
├── assets/
│   ├── showcase/               # 中英文产品设计图册（zh/ 与 en/）
│   ├── tally-poster.jpg        # 手机远控实机宣传图
│   └── tally-mobile-demo.mp4   # 手机远控实机演示视频
├── server/
│   └── coord/                  # 可选自托管远控协调与加密推送服务（Docker）
├── shared/                     # 单一真源：i18n、视觉令牌、协议契约、默认网络与发布模板
├── scripts/                    # 跨端核心编译、i18n / 版本 / 令牌 / STUN 同步校验脚本
├── tests/
│   └── WindowsListen/          # Windows 转写与长摘要回放测试
├── third_party/                # 第三方开源传输核心与运行依赖
└── THIRD_PARTY_LICENSES/       # 第三方开源许可保留文件（参见 NOTICE）
```

---

## 自托管配置与编译期注入钩子

开源仓库的 `shared/network/default_endpoints.json` 默认为空，**不包含任何生产服务器地址、域名或 CA 证书**。局域网、手动 IP 和 Tailscale 直连无需任何服务器；如需跨网设备码查找或自建中继，可直接在「设置 → 自建网络服务」填写协调节点地址并一键自动发现（`/v1/bootstrap`）。官方商业发行包仅在编译期注入 `TALLY_CLOUD_URL`（以及可选的 `TALLY_PINNED_CA_ORIGINS`、`TALLY_CUSTOM_CA_PEM`），登录后由云端动态下发协调节点、直连域名与短期 Pro 中继租约。仓库不含任何中继令牌、签名私钥或 API Key。

检查更新默认使用 GitHub Releases。如需打包私有或自托管发行版，请使用编译期环境变量注入，切勿将真实密钥或私网地址写入 Git：

| 环境变量 | 作用范围 | 用途说明 |
|---|---|---|
| `TALLY_COORD_URL` | 传输核心 | 自建协调服务地址（如 `https://coord.example.com`） |
| `TALLY_RELAY_URL` | 传输核心 | 自建中继服务地址（支持逗号分隔多个） |
| `TALLY_RELAY_AUTH_TOKEN` | 传输核心 | 私有中继鉴权 Bearer Token |
| `TALLY_CLOUD_URL` | 传输核心 / 共享客户端 | 覆盖 Tally Cloud 账号与权益接口地址 |
| `TALLY_CLOUD_ENTITLEMENT_PUBKEY` | 传输核心 / 共享客户端 | 校验云端权益签名的 Ed25519 公钥 |
| `TALLY_CUSTOM_CA_PEM` | 传输核心 | 自签根证书 / 私有 CA PEM 文件路径 |
| `TALLY_RELEASES_PAGE` / `TALLY_RELEASES_LIST_API` / `TALLY_LATEST_RELEASE_API` | 传输核心 / 桌面端 | 覆盖默认 GitHub Releases 更新源（`daQzi/tally`） |
| `TALLY_SPARKLE_PUBLIC_KEY` / `TALLY_SU_FEED_URL` | `products/tally-agent/macos/Scripts/bundle_app.sh` | macOS 自动更新公钥与 `appcast.xml` 地址 |
| `TALLY_KEYSTORE_FILE` / `TALLY_KEYSTORE_PASSWORD` / `TALLY_KEY_ALIAS` / `TALLY_KEY_PASSWORD` | `products/tally-agent/android` | Android Release APK 签名密钥配置 |

自托管协调服务的 Docker 部署说明见 [`server/coord/README.md`](server/coord/README.md) 与 [`server/coord/docker-compose.example.yml`](server/coord/docker-compose.example.yml)。

---

## 本地构建与测试

### 公共校验与协调服务

完整的底层核心单测、多语言校验与贡献流程请参见 [`CONTRIBUTING.md`](CONTRIBUTING.md)。

```bash
python3 scripts/sync_i18n.py --check
python3 scripts/sync_version.py --check
python3 scripts/sync_brushed_reel.py --check
python3 scripts/sync_stun.py --check
python3 -m unittest discover -s server/coord -p 'test_*.py' -v
```

### macOS（`macOS 15.2+`）

```bash
# Tally Agent
./scripts/build_transport_core.sh --macos-universal
cd products/tally-agent/macos
./Scripts/run_tests.sh
./Scripts/package_dmg.sh --universal

# Tally Meeting（独立无传输核心依赖）
cd products/tally-meeting/macos
./Scripts/run_tests.sh
./Scripts/package_meeting_dmg.sh --universal
```

### Windows（`x64`）

```powershell
dotnet run --project tests/WindowsListen/WindowsListen.csproj
.\products\tally-agent\windows\scripts\build.ps1 -Configuration Release -Runtime win-x64
.\products\tally-meeting\windows\scripts\build_meeting.ps1 -Configuration Release -Runtime win-x64
```

安装程序使用 Inno Setup 6 编译 `products/tally-agent/windows/installer/Tally.iss` 与 `products/tally-meeting/windows/installer/TallyMeeting.iss`。

### Android

```bash
./scripts/build_transport_core.sh --android
cd products/tally-agent/android
./gradlew :app:testDebugUnitTest assembleDebug --no-daemon
```

### iOS（`iOS 17+`）

```bash
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
./products/tally-agent/ios/scripts/test_video_startup.sh
./products/tally-agent/ios/scripts/build_ios.sh --simulator
./products/tally-agent/ios/scripts/build_ios.sh --unsigned-ipa
```

---

## 微信交流

<p align="center">
  <a href="assets/wechat-qr.png">
    <img src="assets/wechat-qr.png" alt="Tally 微信交流二维码" width="220" />
  </a>
</p>
<p align="center">欢迎用微信扫码，交流 Tally 的使用心得和建议。</p>

---

## 开源协议

Tally 的原创代码采用 [Apache License 2.0](LICENSE) 开源，允许商用、修改和再分发。再分发时请附上协议，保留适用的版权与归属声明，并在修改过的文件中注明改动。第三方依赖版权与许可声明保留于 [`NOTICE`](NOTICE) 与 [`THIRD_PARTY_LICENSES/`](THIRD_PARTY_LICENSES/)。
