# Tally 开发与构建交付约束

本文件适用于 `/Users/wangzhiwei/Documents/tally` 及其所有子目录。目标是让不同 AI 在同一仓库里按一致的规则修改代码、同步跨端真源、运行测试、提交代码和构建打包，不靠猜测决定目录、脚本入口或发布行为。用户对当前任务的明确要求优先；不要用过时文档或历史发行说明覆盖已经验证的源码现状。

## 工作区与目录

`/Users/wangzhiwei/Documents/tally` 是 Tally 四端原生应用及配套传输、协调源码的独立单仓（远端 `origin` 为 `https://github.com/daQzi/tally.git`）。与工作区外的其他目录或并行项目（如 `Tally-V2`、`Cuedot` 等）严格隔离：除非用户明确点名，否则不读取、不修改、不跨仓库复制或搬运文件，也不在 `Documents` 下另建平行副本或手工快照目录。

| 目录 / 文件 | 负责范围 |
| --- | --- |
| `packages/tally-shared-apple/` | 跨产品 Apple 共享 SwiftPM 包（`TallySharedCore` 账号/权限/配置/日志 + `TallySharedUI` 视觉令牌/动效/壳层组件） |
| `packages/tally-shared-windows/` | 跨产品 Windows 共享 .NET 8 WPF 类库（`Tally.Shared.csproj`、10 语种词库、共享图标与严格 Pin TLS 云客户端） |
| `products/tally-agent/macos/` | Tally Agent macOS 15.2+ 桌面端（独立 SwiftPM：`DingPinCore`、`DingPin`、`DingPinVirtualDisplay`、`TallyHook`、`Scripts/`、`Tests/DingPinCoreTests/`） |
| `products/tally-agent/windows/` | Tally Agent Windows x64 桌面端（独立 `DingPin.sln`、.NET 8 WPF + C++17 `native/` 媒体层、`scripts/build.ps1`、`installer/Tally.iss`） |
| `products/tally-agent/android/` | Tally Agent Android 客户端（Kotlin + Jetpack Compose + NDK/JNI，`arm64-v8a`，`applicationId = app.tally.remote`） |
| `products/tally-agent/ios/` | Tally Agent iOS / iPadOS 17+ 客户端（SwiftUI、`generate_xcodeproj.py` 生成的 `DingPin.xcodeproj`、`scripts/build_ios.sh`） |
| `products/tally-meeting/macos/` | Tally Meeting macOS 15.2+ 免费桌面端（独立 SwiftPM：`TallyMeetingCore`、`TallyMeeting`、`Tests/TallyMeetingCoreTests/`，零 `openuu`/Sparkle 依赖） |
| `products/tally-meeting/windows/` | Tally Meeting Windows x64 免费桌面端（独立 `TallyMeeting.sln`、.NET 8 WPF + WASAPI/Sherpa、`scripts/build_meeting.ps1`、`installer/TallyMeeting.iss`） |
| `third_party/openuu/` | Tally Agent 四端共用的 Rust QUIC / Iroh / WebRTC 传输核心（`openuu-core`）及 C FFI 头文件 `crates/openuu-core/include/openuu_core.h` |
| `shared/` | 跨产品跨端唯一真源：`i18n/`（10 语种词库）、`brand/`（Brushed Reel 令牌与品牌资源）、`protocol/`（传输/扩展控制/云账号契约）、`network/`（默认端点与公开 CA `tally-origin.crt`）、`release/`（最低支持版本与发布页模板） |
| `server/coord/` | 可选自托管协调服务与加密推送中继（FastAPI + SQLite + Docker） |
| `scripts/` | 传输核心跨端编译、i18n / 版本 / 视觉令牌 / STUN 同步校验、发布整理及本地模拟服务脚本 |
| `tests/` | Windows 听会回放测试（`WindowsListen`） |
| `.github/` | 多平台 CI / 发布工作流（`workflows/ci-multiplatform.yml`）与版本发行说明（`releases/v*.md`） |
| `LICENSE` / `NOTICE` / `THIRD_PARTY_LICENSES/` | Apache-2.0 开源协议与第三方依赖版权/许可保留文件 |

对外产品线分为 **Tally Agent**（`app.tally.desktop` / `app.tally.ios` / `app.tally.remote`，四端）与 **Tally Meeting**（`app.tally.meeting`，免费双 PC 端），URI Scheme 为 `tally://`；用户可见文案和多语言词库中严禁出现 `openuu` 字样。代码和工程内部沿用既有的 `DingPin`、`dingpin_*`、`openuu` 符号（如 `DingPin.csproj`、`DingPin.xcodeproj`、`DingPinCore`、`dingpin_ext`、`dingpin_transport.dll`、`libopenuu_core.a`、包名 `app.dingpin.remote` / `ren.onekb.openuu` 及传输层握手 ALPN/SNI/Header 常量），未经用户明确要求不要顺手重命名内部符号或传输握手标识，以免破坏多端构建和已有协调/中继节点的兼容性。

## 单一真源、产品与安全边界

下列约束来自仓库既有工程机制与安全底线，修改这些边界需得到用户明确要求，不能由实现顺手改变。

### 单一真源（禁止手改生成文件）

- **10 语种文案**：唯一真源为 `shared/i18n/{common,desktop,mobile,macos_legacy,infoplist}.json`。增改文案后必须运行 `python3 scripts/sync_i18n.py --generate --check`，不要手改各端生成的 `.lproj/*.strings`、`products/tally-agent/android/app/src/main/assets/i18n/*.json`、`res/values*/strings.xml` 或 `packages/tally-shared-windows/Resources/Strings/*.json`。
- **Brushed Reel 视觉令牌**：唯一真源为 `shared/brand/brushed-reel.tokens.json`。修改后运行 `python3 scripts/sync_brushed_reel.py` 同步四端 `BrushedReelTokens.{swift,kt,cs}` 并用 `--check` 校验。界面设计沿用 `DESIGN.md`（黑底读数条 + 金属拉丝面板、单红点信号灯、克制无浮空阴影卡片；移动端兼顾安全区、横竖屏与触控）。
- **STUN 探测列表**：唯一真源为 `shared/protocol/stun-servers.json`。修改后运行 `python3 scripts/sync_stun.py` 同步到 `third_party/openuu/crates/openuu-core/src/wan.rs` 并用 `--check` 校验。
- **全端版本号与构建号**：统一使用 `python3 scripts/sync_version.py --set <semver> --build <int>` 同步 macOS Agent/Meeting 与 iOS `Info.plist`、iOS `generate_xcodeproj.py` 与 `project.pbxproj`、Windows `DingPin.csproj` / `Tally.Shared.csproj` / `TallyMeeting.csproj` 与 `Tally.iss` / `TallyMeeting.iss`、Android `build.gradle.kts`，再用 `--check` 校验；禁止只改其中部分平台。
- **iOS 工程文件**：`products/tally-agent/ios/DingPin.xcodeproj/project.pbxproj` 由 `python3 products/tally-agent/ios/generate_xcodeproj.py` 生成。增删 Swift 文件或资源后必须重新运行该脚本，不要手工编辑 `project.pbxproj`；共享动效 UI 源码由 `packages/tally-shared-apple/Sources/TallySharedUI/Motion/` 统一维护。

### 协议、功能与安全底线

- 四端共用协议契约以 `shared/protocol/` 为准。修改 `dingpin_ext` 消息、配对 URI、Live Workspace、Phone Studio、云账号/权益协议或 `openuu_core.h` C FFI 时，必须同步检查 macOS、Windows、Android、iOS 四端接入与对应测试，不要只改一个端就宣称全端兼容。
- 外发类动作坚持「结果的最后一米留给用户」，不越权自动发送消息或提交外部操作；`shared/pi` 运行时保持子进程隔离与只读工具白名单，不内置无授权 Shell、点击或文件写入工具。
- 本仓库原创代码采用 Apache-2.0 协议开源，第三方组件许可保留于 `NOTICE` 与 `THIRD_PARTY_LICENSES/`。新增或升级第三方依赖（特别是升级 `shared/pi` 中的 Node 运行时时核对 `shared/pi/NODE-LICENSE.txt`）必须同步核对并更新许可声明。
- **零硬编码秘密**：`shared/network/default_endpoints.json` 与 `shared/network/tally-origin.crt` 只存放公开默认地址与公开 CA 证书。严禁把私有中继令牌、AI API Key、Bearer/Refresh Token、兑换码明文、CA 私钥、Sparkle Ed25519 私钥、Android Keystore（`*.jks` / `*.keystore` / `keystore.properties`）、Apple 签名证书或私有内网地址写入源码、测试夹具、日志或提交记录。
- 私有或自托管发行版一律通过编译期环境变量注入（`TALLY_COORD_URL`、`TALLY_RELAY_URL`、`TALLY_RELAY_AUTH_TOKEN`、`TALLY_CLOUD_URL`、`TALLY_CLOUD_ENTITLEMENT_PUBKEY`、`TALLY_CUSTOM_CA_PEM`、`TALLY_RELEASES_*`、`TALLY_SPARKLE_*`、`TALLY_KEYSTORE_*` 等，见 `SECURITY.md` 与 `third_party/openuu/crates/openuu-core/build.rs`）；本机临时覆盖只写入 `.gitignore` 已忽略的本地文件。
- 不写只返回成功的占位接口，不吞异常，不用关闭 TLS 校验、放宽全站权限或跳过来源/签名校验让测试通过。涉及账号、权益快照、配额或中继令牌的能力必须严格校验签名与服务端状态，不能通过客户端本地开关或篡改本地缓存取得权限。展示给用户的报错必须简洁可理解，不暴露内部堆栈、原始上游响应体或敏感凭据。

## 开发规范

1. 开始修改前先读本文件、相关模块 `README.md` / `CONTRIBUTING.md`，并执行 `git status --short --branch`。工作区有未提交改动时先理解其来源并完整保留用户或并行任务的工作；严禁使用 `git reset --hard`、强制 checkout、`git clean`、删除用户文件或重写历史来“清干净”。
2. 沿用各端既定工具链与代码约定，不随意更换框架或做无关格式化：
   - **macOS**：`macOS 15.2+`，Swift 6 严格并发模式（`.swiftLanguageMode(.v6)`），SwiftPM；
   - **iOS**：`iOS 17+`，SwiftUI，`generate_xcodeproj.py` 管理工程；
   - **Android**：Kotlin + Jetpack Compose，JDK 17，Android SDK 35，NDK `28.2.13676358`，CMake `3.22.1`，仅 `arm64-v8a`；
   - **Windows**：Windows x64，.NET 8 WPF + C++17 Native Media；
   - **传输核心**：Rust stable（`third_party/openuu`）；
   - **Pi 运行时**：Node.js 24（`shared/pi`，保留 optional dependencies，安装使用 `npm ci --ignore-scripts`）；
   - **协调服务**：Python 3.11+ FastAPI（`server/coord`）。
3. 优先小范围根因修复，不顺手重构无关模块；新增依赖需说明必要性、包体/离线影响与许可证兼容性。
4. 修问题尽量补可复现的回归测试；协议、鉴权、配额、加密、并发或断连重连改动必须覆盖服务端拒绝路径、超时/取消与异常边界，不能只测正常路径，也不能删断言或放宽校验凑绿灯。
5. 能由源码和既有约定推导的技术选择自行完成，不反复向用户确认；只有缺少外部凭据、会扩大到无关范围或无法安全回退的决定才提出一个最小问题。默认用简洁中文沟通，用户要求深入时再展开。

## 构建与测试规范

按改动范围先跑相关定向校验与测试，再做必要构建；不要无故跳过前置核心构建，也不要在通过后无理由反复扩大范围。

### 1. 共享校验与脚本测试（改 `shared/`、`scripts/`、i18n、版本号、视觉令牌、STUN 或发版前必跑）

```bash
python3 scripts/sync_i18n.py --check
python3 scripts/sync_version.py --check
python3 scripts/sync_brushed_reel.py --check
python3 scripts/sync_stun.py --check
python3 -c 'import json; json.load(open("shared/brand/theme_tokens.json"))'
python3 -m unittest discover -s scripts -p 'test_*.py' -v
```

### 2. Rust 传输核心（`third_party/openuu`）

```bash
cargo test --manifest-path third_party/openuu/Cargo.toml -p openuu-core
```

只要改动了 `third_party/openuu/`、`shared/network/` 或注入了编译期端点/CA 环境变量，构建对应客户端前**必须**先重编传输核心：

```bash
./scripts/build_transport_core.sh --macos              # 或 --macos-universal
./scripts/build_transport_core.sh --android
./scripts/build_transport_core.sh --ios-sim            # 或 --ios-device / --ios
./scripts/build_transport_core.sh --windows            # Windows 环境或配置交叉工具链时
```

### 3. 协调服务

```bash
# 自托管协调与盲推服务
python3 -m unittest discover -s server/coord -p 'test_*.py' -v
```

### 4. macOS 客户端（`products/tally-agent/macos` & `products/tally-meeting/macos`）

```bash
# Tally Agent
./scripts/build_transport_core.sh --macos              # 正式通用包改用 --macos-universal
cd products/tally-agent/macos
./Scripts/run_tests.sh                                 # 自动处理 CommandLineTools SDK 与 testing plugin
./Scripts/bundle_app.sh                                # 调试打包；本机需保留 TCC 权限时加 --local-tally
./Scripts/package_dmg.sh --universal                   # 正式通用 DMG（需先编 --macos-universal 核心）

# Tally Meeting（独立无 openuu 依赖）
cd products/tally-meeting/macos
./Scripts/run_tests.sh
./Scripts/bundle_meeting_app.sh                        # 调试打包；正式包改用 --release
./Scripts/package_meeting_dmg.sh --universal           # 正式通用 DMG
```

- 本机频繁重编并希望保留录屏/辅助功能/音频权限时，先一次性执行 `./products/tally-agent/macos/Scripts/setup_local_codesign.sh` 建立 `Tally Local Dev` 签名身份，再带 `--local-tally` 构建。
- 通用发布包必须校验：`lipo -archs "build/Tally Agent.app/Contents/MacOS/Tally"` 同时包含 `arm64` 与 `x86_64`，`codesign --verify --deep --strict "build/Tally Agent.app"` 通过，且 `otool -arch <arch> -L` 不存在对 `openuu` 的动态库依赖。

### 5. iOS 客户端（`products/tally-agent/ios`）

```bash
./products/tally-agent/ios/scripts/test_video_startup.sh
./products/tally-agent/ios/scripts/build_ios.sh --simulator     # 内部会校验 i18n、重生 xcodeproj 并编 sim 核心
./products/tally-agent/ios/scripts/build_ios.sh --unsigned-ipa  # 生成未签名 IPA 并跑 scripts/ios_ipa.py 校验
```

### 6. Android 客户端（`products/tally-agent/android`）

```bash
./scripts/build_transport_core.sh --android                     # 输出 jniLibs-static/arm64-v8a/libopenuu_core.a
cd products/tally-agent/android
./gradlew :app:testDebugUnitTest assembleDebug --no-daemon      # 或 ./scripts/build_apk.sh
./scripts/build_apk.sh --release                                # 需 TALLY_KEYSTORE_* 或本地 keystore.properties
```

Release APK 必须经 `build-tools/35.0.0/apksigner verify --print-certs` 验证签名证书 SHA-256。

### 7. Windows 客户端（`products/tally-agent/windows` & `products/tally-meeting/windows`，需 Windows x64 环境或 CI `windows-latest`）

```powershell
dotnet run --project tests/WindowsListen/WindowsListen.csproj
.\products\tally-agent\windows\scripts\build.ps1 -Configuration Release -Runtime win-x64
.\products\tally-meeting\windows\scripts\build_meeting.ps1 -Configuration Release -Runtime win-x64
```

- Agent `build.ps1` 会依次校验 i18n、编译 `dingpin_transport.dll` 与 `dingpin_win_media.dll` 并发布自包含 WPF 目录 `products/tally-agent/windows/build/publish-win-x64`；Meeting `build_meeting.ps1` 会发布无传输依赖的 `products/tally-meeting/windows/build/publish-meeting-win-x64`。
- 安装程序由 Inno Setup 6 编译 `products/tally-agent/windows/installer/Tally.iss` 输出 `Tally-Agent-v<version>-Windows-Setup-x64.exe`，编译 `products/tally-meeting/windows/installer/TallyMeeting.iss` 输出 `Tally-Meeting-v<version>-Windows-Setup-x64.exe`。
- 在 macOS 本机改动 Windows 代码后，未在 Windows 实机或 CI 编译运行前，严禁写成“Windows 已通过构建或验证”。

## 打包、产物与发布规则

- **构建产物归位，禁止目录蔓延**：各平台本地产物保留在既有默认构建目录（`products/tally-agent/macos/build/`、`products/tally-meeting/macos/build/`、`products/tally-agent/ios/build/`、`products/tally-agent/android/app/build/outputs/apk/`、`products/tally-agent/windows/build/`、`products/tally-meeting/windows/build/`），不要在仓库内外另建 `最终版`、`最新版2`、`release_final`、日期拷贝等平行目录，也不要把临时 `dist/`、`release/` 留作未跟踪垃圾或提交进 Git（`packages/` 为跨产品共享源码目录）。
- **正式发布标准产物与元数据**（与 `.github/workflows/ci-multiplatform.yml` 及 `scripts/prepare_release.py` 保持一致）：
  - `Tally-Agent-v<version>-macOS-universal.dmg` / `Tally-Agent-v<version>-macOS-universal.zip`（Tally Agent macOS 通用镜像与 Sparkle 更新包）
  - `Tally-Meeting-v<version>-macOS-universal.dmg`（Tally Meeting macOS 免费通用镜像）
  - `Tally-Agent-v<version>-Windows-Setup-x64.exe` / `Tally-Meeting-v<version>-Windows-Setup-x64.exe`（Windows x64 自包含安装程序）
  - `Tally-Agent-v<version>-Android-arm64.apk`（正式签名 ARM64 APK，配套 `android-install.json`）
  - `Tally-Agent-v<version>-iOS-unsigned.ipa`（未签名 IPA，需用户自签安装；不可满足强制更新门槛）
  - 配套文件：`appcast.xml`、`latest.json`、`SHA256SUMS.txt`、`Tally-v<version>-Licenses.tar.gz`
- **发布顺序与闸门**（先校验，后原子落地，失败保留原状）：
  1. 用 `python3 scripts/sync_version.py --check` 确认四端版本与构建号一致，且与目标 tag `v<version>` 完全匹配；
  2. 确认 `.github/releases/v<version>.md` 已就绪且非空；
  3. 确保 `validate-shared` 与四端构建/测试全部通过，没有跳检或半套产物；
  4. 通过 `python3 scripts/prepare_release.py` 在临时目录暂存并完成 Sparkle Ed25519 签名验证、`apksigner` 证书指纹比对、`aapt dump badging`（包名 `app.tally.remote`、应用名 `Tally`、版本一致）、未签名 IPA 校验、最低支持版本策略与 `SHA256SUMS.txt` 生成；全部通过后再原子替换目标目录并回检 `sha256sum -c SHA256SUMS.txt`；
  5. 严禁覆写或重指已经存在的 Release Tag。
- 本地打包不等于线上发布。未经用户明确授权，不得触发 GitHub Release、推送 `v*` 标签、修改线上协调/中继服务配置、替换更新源，也不得重启用户正在使用的应用。

## Git 提交与远端

- 只有用户明确要求提交时才执行 `git commit`。提交前逐项检查 `git status` 和暂存清单，只加入本任务相关的源码、协议、测试、同步生成文件和文档。
- 严禁提交任何秘密、本地配置、缓存与构建产物：`.env`、`.env.*`、`shared/network/default_endpoints.local.json`、`shared/network/*.pem`、`*.jks`、`*.keystore`、`products/tally-agent/android/keystore.properties`、`products/tally-agent/android/local.properties`、`*.sqlite*`、`state.json`、`products/tally-agent/macos/Vendor/`、`packages/*/.build/`、`products/*/*/.build/`、`products/*/*/build/`、`products/tally-agent/ios/Frameworks/`、`products/tally-agent/android/app/src/main/jniLibs-static/`、`products/tally-agent/windows/native/build/`、`products/tally-agent/windows/native/out/`、`third_party/openuu/target/`、`dist/`、`release/`、`__pycache__/`、`.idea/`。
- 用户没有要求时不 `git push`、不打 tag、不修改远端、不改默认分支、不 `force push`。
- 提交信息清楚说明真实改动与目的（延续仓库 Conventional Commits 惯例，如 `feat(macos): ...`、`fix(android): ...`、`ci: ...`、`docs: ...`，或简洁中文）。提交后汇报短哈希、分支和工作区是否干净；不能把包含未提交改动的产物说成由该提交完整生成。

## 验证口径与交接

- 严格区分不同级别的验证证据：脚本/静态检查、单元测试、回放测试、本地构建打包、模拟器运行、真机实测、CI 全平台构建、正式 Release 上线。报告时逐项说明实际检查了什么、哪些没有检查。
  - 编译通过不等于功能验收；
  - 仅在 macOS 本地修改不等于 Windows 已编译通过；
  - iOS 模拟器构建或未签名 IPA 不等于真机签名验收；
  - 本地打包不等于 GitHub Release 已上线或线上服务已更新。
- 任务完成后的简短交接需包含：改了什么及原因、涉及文件、实际运行的验证命令与结果（及未覆盖限制）、Git 提交状态（是否已提交及短哈希）、以及如涉及构建时的实际产物路径。
