<div align="center">

# Tally

**重要窗口，亮灯叫你 · 把电脑装进口袋。**

*一句话交代，跟到有结果——离开的时候不用盯，回来的时候正好接上；人在路上，也能从手机接着做。*

<p>
  <img src="https://img.shields.io/badge/version-v1.0.0-E8392B?style=flat-square" alt="Version v1.0.0" />
  <img src="https://img.shields.io/badge/license-Apache%202.0-1E2022?style=flat-square" alt="License Apache 2.0" />
  <img src="https://img.shields.io/badge/platforms-macOS%20%C2%B7%20Windows%20%C2%B7%20Android%20%C2%B7%20iOS-141515?style=flat-square" alt="Platforms" />
  <img src="https://img.shields.io/badge/i18n-10%20Languages-4A4E52?style=flat-square" alt="10 Languages" />
</p>

[English](README.md) · [项目主页](https://tally.code1024.cc) · [参与贡献](CONTRIBUTING.md) · [安全策略](SECURITY.md) · [微信交流](#微信交流)

</div>

![Tally 产品设计总览 — 重要窗口亮灯叫你，把电脑装进口袋](assets/showcase/zh/01-hero.jpg)

---

## 窗口持续盯守 & 18 个开箱即用 Bot

演播室里，导播切到哪台摄像机，那盏红灯（**Tally Light**）才亮。Tally 采用**本地规则优先（无变化不消耗模型）**、按需调用分析，只在真正命中条件或需要你确认时亮灯提醒；所有外发类能力坚持**「结果的最后一米留给你」**——消息只拟草稿、工单只整理格式，绝不越权自动提交（支持 Webhook 推送与在席防打扰路由）。

![Tally 18 个内置 Bot 矩阵](assets/showcase/zh/02-watch-bots.png)

---

## 编程协作 · 结束 ≠ 测试通过

原生接入 **Claude Code、Codex、Cursor、Antigravity、Gemini CLI、Cline、OpenCode、GitHub Copilot CLI、Kimi Code、Qwen Code** 等 19+ 编程工具及自定义 CLI。仅有退出信号时不误报成功，自动保留报错片段与上下文依据；**「停这条就停这条」**——关闭关注绝不会终止你正在运行的终端或 IDE。

Mac 和 Windows 首次启动 Tally 时会自动检测本机工具、合并事件配置。以后安装了新工具，重启 Tally 即可补齐；手动卸载的集成会跳过。首次接入 Codex 时，若弹出授权提示，确认一次即可接入 Tally 的 6 类事件。已信任的配置无需重复确认。若当前 Codex 版本不支持在 Tally 内确认，请在 Codex 的 Hook 设置中检查后新开会话。

在「设置 → Agent 原生集成」可检查授权和最近收到事件的时间。默认只提醒正在关注的窗口，需要接收其他会话的提醒时，打开「未手动关注时也自动提醒」。

![Tally 编程助手联动与测试核验](assets/showcase/zh/03-coding-hooks.png)

---

## 听窗笔记 & 本地知识库

遵循源自 1960 年代演播室仪器的克制界面设计：系统音频 + 麦克风双轨采集、支持离线与云端语音转写、自动关联关键窗口画面并导出图文笔记与复习题；搭配隔离运行的只读问答与本机全文检索（自带 API Key 或本地 Ollama 即可离线使用），支持自定义技能与按需授权工具，毫秒级定位到历史原话与资料出处。

![Tally 音画同步听窗笔记与本地知识库](assets/showcase/zh/04-listen-notes.png)

---

## 手机伴侣与单窗级跨端远控

支持 **macOS**、**Windows**（含锁屏与管理员界面后台服务）↔ **Android**、**iOS / iPadOS**。手机端只显示选中的单个应用窗口并自适应竖屏布局，应用随手切换；支持局域网自动发现、跨网加密直连与 Tailscale 直连，并配备**电脑纯黑防窥幕布**、扫码加密配对与一键紧急中止。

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

内置 `简体中文`、`繁體中文`、`English`、`日本語`、`한국어`、`Deutsch`、`Español`、`Français`、`Português (BR)`、`Русский` **10 语种系统跟随**，无付费门槛、生产 IP 或私有密钥，采用 **Apache-2.0 协议开源，由社区共同维护**；`v1.0.0` 已验证四端工程底座，后续将面向**「一处入口 · 几件事并行 · 人机共驾」**继续演进。

![Tally 开源架构与产品演进路线图](assets/showcase/zh/06-craft-roadmap.png)

---

## 仓库目录结构

```text
Tally/
├── apps/
│   ├── macos/               # macOS 桌面端应用
│   ├── windows/             # Windows 桌面端应用与安装程序
│   ├── android/             # Android 手机伴侣客户端
│   └── ios/                 # iOS / iPadOS 手机伴侣客户端
├── assets/
│   ├── showcase/            # 中英文产品设计图册（zh/ 与 en/）
│   ├── tally-poster.jpg     # 手机远控实机宣传图
│   └── tally-mobile-demo.mp4# 手机远控实机演示视频
├── server/
│   └── coord/               # 可选自托管远控协调服务（Docker）
├── shared/                  # 共享配置、10 语种词库、预设 Bot 模板与辅助模块
├── scripts/                 # 跨端编译、多语言与版本号同步等构建脚本
├── third_party/             # 第三方开源传输核心与运行依赖
└── THIRD_PARTY_LICENSES/    # 第三方开源许可保留文件（参见 NOTICE）
```

---

## 自托管配置与编译期注入钩子

四端默认使用 `https://61.184.23.186` 进行设备码查找和必要的加密中继，仅对此 HTTPS 地址信任随应用提供的 CA 公共证书。默认不含中继令牌。可在关于或更新页面连续点击当前版本号 10 次，进入「运维与调试」，修改或清空两个地址后保存并重启。局域网和手动 IP / Tailscale 直连无需这些服务。

桌面端的 OpenAI 兼容地址默认是 `https://api.code1024.cc/v1`，API Key 留空，需自行填写。检查更新使用 GitHub Releases。

如需打包私有或自托管发行版，请使用编译期环境变量注入，切勿将真实密钥或私网地址写入 Git：

| 环境变量 | 作用范围 | 用途说明 |
|---|---|---|
| `TALLY_COORD_URL` | 传输核心 | 自建协调服务地址（如 `https://coord.example.com`） |
| `TALLY_RELAY_URL` | 传输核心 | 自建中继服务地址（支持逗号分隔多个） |
| `TALLY_RELAY_AUTH_TOKEN` | 传输核心 | 私有中继鉴权 Bearer Token |
| `TALLY_CUSTOM_CA_PEM` | 传输核心 | 自签根证书 / 私有 CA PEM 文件路径 |
| `TALLY_RELEASES_PAGE` / `TALLY_RELEASES_LIST_API` / `TALLY_LATEST_RELEASE_API` | 传输核心 / 桌面端 | 覆盖默认 GitHub Releases 更新源（`daQzi/tally`） |
| `TALLY_SPARKLE_PUBLIC_KEY` / `TALLY_SU_FEED_URL` | `apps/macos/Scripts/bundle_app.sh` | macOS 自动更新公钥与 `appcast.xml` 地址 |
| `TALLY_KEYSTORE_FILE` / `TALLY_KEYSTORE_PASSWORD` / `TALLY_KEY_ALIAS` / `TALLY_KEY_PASSWORD` | `apps/android` | Android Release APK 签名密钥配置 |

自托管协调服务的 Docker 部署说明见 [`server/coord/README.md`](server/coord/README.md) 与 [`server/coord/docker-compose.example.yml`](server/coord/docker-compose.example.yml)。

---

## 本地构建与测试

### 公共校验与端到端检查

完整的底层核心单测、多语言校验与贡献流程请参见 [`CONTRIBUTING.md`](CONTRIBUTING.md)。

```bash
# 校验 10 语种词库、版本号与视觉规范
python3 scripts/sync_i18n.py --check
python3 scripts/sync_version.py --check
python3 scripts/sync_brushed_reel.py --check

# 运行协调服务单元测试
python3 -m unittest discover -s server/coord -p 'test_*.py' -v
```

### macOS（`macOS 15.2+`）

```bash
./scripts/build_transport_core.sh --macos-universal
cd apps/macos
./Scripts/run_tests.sh
./Scripts/bundle_app.sh --release
```

### Windows（`x64`）

```powershell
.\apps\windows\scripts\build.ps1 -Configuration Release -Runtime win-x64
```

可选使用 `apps/windows/installer/Tally.iss` 或 `apps/windows/installer/Tally.nsi` 打包安装程序。

### Android

```bash
./scripts/build_transport_core.sh --android
cd apps/android
./gradlew testDebugUnitTest assembleDebug --no-daemon
```

### iOS（`iOS 17+`）

```bash
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
./apps/ios/scripts/build_ios.sh --simulator
./apps/ios/scripts/build_ios.sh --unsigned-ipa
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
