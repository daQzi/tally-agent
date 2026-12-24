# 单软件远控画面布局设计

状态：四端代码已接入新版协议，已完成本地构建和策略回放，等待四条真机路径验收。
日期：2026-12-24。
适用范围：本仓库 Tally Agent 的 macOS / Windows 主机和 iOS / Android 客户端。
实现前基线：f75cb53。

### 本地实现与验证记录

- 新版协议和跨端回放分别见 [window-layout.json](shared/protocol/window-layout.json) 与 [window-layout-cases.json](shared/protocol/window-layout-cases.json)。query 的 requestId 对应查询本身，clientRevision 对应主机最近受理的变更。手机使用状态中的会话、目标代次、窗口、软件标识和 stateRevision 排除旧回包。状态超时后只查询，不重复改变窗口。
- iOS / Android 只在确认后记录偏好。键为 remote.windowLayout.v1.{hostId}.{bundleId}，值为 original、maximize 或 dedicated；restore 确认后删除当前键。没有旧键读取或迁移。
- Mac 的布局入口在 CompanionController.handleLayout，几何和恢复在 MobileViewportCoordinator、VirtualDisplayManager。Windows 位于 RemoteHostController.Layout.cs、Viewport/LayoutSequence.cs 和 Viewport/MobileViewportCoordinator.cs。两端通过 dingpin_ext 传输，无需改变公共 FFI。
- macOS 从手机适配回到电脑布局时，先按两种尺寸中较小的宽、高缩窗，移出虚拟屏后再恢复原尺寸。首次归位未确认时，按 180、450、850 毫秒间隔最多再试三次，同批窗口共享 3 秒重试预算。重试重新核对窗口身份和恢复记录，后台暂停救援；只在确认归位或窗口已销毁后清除对应记录。普通切换继续尊重用户已接管的位置。
- 本地验证：macOS Swift 构建及 109 项测试；iOS 模拟器构建及视频、工作区和布局回放；Android 调试版构建及 93 项单元测试；共享脚本 9 项及十语言、版本、主题、STUN 检查。WindowsRemote 的纯 .NET 回放已在 macOS 上运行，WPF 项目仅完成跨平台编译检查。
- 未验收：Windows x64 原生媒体库与桌面运行、四条真机组合，尤其是高 DPI、外接屏拔除、辅助功能授权变化、手动接管、崩溃恢复和放大后的点按位置。没有发布或替换在用客户端。

## 1. 已确定的产品决定

本方案采用用户最新要求：只做新版，手机端和电脑端同步升级。不实现旧协议兼容、旧界面回退、旧偏好迁移或双套布局逻辑。协议不匹配时明确提示双方更新，不猜测、不走旧路径。

主界面保留两个选择，第二项建议命名为“电脑布局”，以免开启放大后仍叫“电脑原样”产生误解。内部模式值继续使用 dedicated / original，名称不决定行为。

| 手机上的选择 | 实际行为 | 默认与限制 |
| --- | --- | --- |
| 手机适配 | macOS 使用独立虚拟屏，按手机画布适配目标软件；退出时还原 | 仅在主机确实具备能力且有控制权限时可选 |
| 电脑布局 | 保持电脑上的窗口尺寸和位置；手机自行缩放、平移画面 | 新电脑、新软件默认选择 |
| 电脑布局下的“放大窗口”开关 | 将当前窗口放大到所在显示器的可用区域；关闭或退出后按恢复规则处理 | 默认关闭；macOS 和 Windows 均纳入本次交付 |

具体决定：

1. 放大是占满显示器可用区域，保留系统菜单栏、Dock 或任务栏；macOS 不进入系统全屏 Space。
2. 新版移除真实屏幕上的手机比例 fit 模式。Windows 原有 fit 有实际实现，这里是明确停止提供该产品能力，不能称作清理无效功能。
3. Windows 本次提供电脑布局及放大，不新增虚拟显示驱动。Windows 隐藏手机适配选择并说明原因；不能宣称两种模式在所有主机都可用。
4. 设置按“电脑 + 软件”保存。第一次使用默认电脑布局、放大关闭；已有新版选择则恢复该选择。
5. 整台桌面模式只保留手机端画面缩放和平移，不显示会改变主机窗口的布局选项。只读观看同样不提供窗口布局操作。
6. 手机适配会把目标软件的相关窗口暂时移离原位。承诺不修改实体屏分辨率、不调整无关应用，不能承诺电脑完全没有可见变化。

界面复用现有远控面板、控件和设计令牌，不另做设置中心。说明文案只在操作附近出现：放大窗口会改变电脑上该窗口的尺寸。

## 2. 与当前代码的衔接

| 已核对的现有实现 | 本次使用方式 |
| --- | --- |
| macOS CompanionController 的 enqueueOpenUUSessionEvent / drainOpenUUSessionEvents | 复用同一会话串行队列；把新版布局、窗口焦点切换、显式还原都纳入该队列 |
| macOS VirtualDisplayManager 的移动台账、originalPhysicalFrame、验证还原、停用显示器机制 | 管理虚拟屏及窗口返回实体屏，不另造一套虚拟显示实现 |
| macOS MobileViewportCoordinator 的 placedRecords、恢复台账、屏幕工作区及进程身份检查 | 复用几何适配、放大及还原的底层能力，纠正自动恢复的强制参数使用 |
| Windows MobileViewportCoordinator 的摆放台账和恢复生命周期 | 复用通用记录与恢复，补全原生最大化及 WINDOWPLACEMENT，不再对外提供 fit |
| Android 已出现的 window_layout、放大状态和按应用偏好代码 | 作为尚未验收的工作区实现核对，按本方案统一，不能只接 UI 就认定完成 |
| Rust 已有通用 dingpin_ext 透传 | 沿用扩展通道；本方案不要求新增 Protobuf 消息或改变 FFI ABI |

布局偏好的纯逻辑分别在 iOS / Android 的现有 Core 或 viewport 目录实现，并使用同一组 JSON 测试样例核对。不要只把客户端解析器放进 macOS 的 DingPinCore，再误以为 iOS 和 Android 已共享实现。现有 Apple 共享包包含 macOS 专用依赖，本次不为这项功能扩大包的平台边界。

## 3. 只有一个主机布局控制入口

新增一份主机布局协调器，负责串行编排、状态和恢复责任；底层继续调用现有窗口及虚拟屏实现。macOS 可放在 Companion/WindowLayoutCoordinator.swift，Windows 可放在 Services/Viewport/WindowLayoutCoordinator.cs。

手机不再连续发送 adapt_config、mobile_viewport、window_layout 三条命令来拼一次切换。一次请求携带完整目标状态；尺寸变化也通过同一入口更新，由现有画布变化门限过滤键盘抖动等无效更新。新会话开始时主机只建立原样捕获，useVirtualDisplayMode 初始为 false；拿到已绑定目标的新布局请求后，才应用已保存的选择，不能沿用 allowControl=true 就提前建立并搬动窗口的默认路径。

~~~mermaid
flowchart LR
    A[手机提交目标布局] --> B[主机校验权限和目标]
    B --> C[同一会话队列]
    C --> D[结束旧布局并验证还原]
    D --> E[应用新布局]
    E --> F[回读窗口和捕获状态]
    F --> G[回报实际结果]
    G --> H[手机确认显示和保存偏好]
    D -->|失败| R[保留恢复责任并停止切换]
    E -->|失败| R
    F -->|未达到目标| R
~~~

必须保持以下规则：

- 一个连接只有一个改变主机布局的执行序列，因为虚拟显示器是主机共享资源；不能按每个窗口各自并行创建或销毁。
- 每次异步等待后重验连接代次、目标代次、请求版本和权限。macOS 使用 MainActor 也不能代替跨 await 的顺序控制。
- 新请求可以替换尚未开始的旧请求。已经开始的操作先到安全检查点，确认或补偿已有副作用，再执行最新目标，不能直接取消后让两份窗口操作并行。
- 相同请求重试只返回已有结果或当前进度；重复要求最大化不能反复覆盖原窗口记录。目标状态已经达到时直接确认，无需再次操作。
- 同一目标的 dedicated → dedicated 画布更新只更新需要变化的几何和捕获配置，保留虚拟屏及原始基线；不执行归位、销毁和重建。流程图中的结束旧布局仅适用于模式或目标确实改变、或需要清理已有责任的情况。
- 切换应用、断连、暂停访问、撤销控制和停止会话均通过同一个清理入口。恢复本会话已造成的改变属于主机清理责任，不能因为权限刚被撤销就跳过。

## 4. 新版协议

协议契约见 shared/protocol/window-layout.json，已在 shared/protocol/README.md 登记。

### 4.1 能力与会话绑定

主机状态中提供：

~~~json
{
  "windowLayout": {
    "protocolVersion": 1,
    "supportsDedicatedDisplay": true,
    "supportsMaximize": true
  }
}
~~~

字段表示实现能力，不保证当前窗口可调整。每个活动目标还要提供当前 allowControl、可调整性和阻止原因。Windows 的 supportsDedicatedDisplay 为 false；supportsMaximize 只有实现和验证到位后才能开放。

活动远控目标确定后，主机在 window_layout_state 中下发 layoutSessionId 和 targetEpoch。layoutSessionId 绑定实际连接代次；开始新目标或切换活动窗口时增加 targetEpoch。客户端不能用自报 ID 获得控制权限；主机必须将这些字段与当前连接、捕获目标和本地授权交叉校验。

客户端要求 protocolVersion 精确匹配。缺失或不匹配即提示“请同时更新手机端和电脑端”，不生成默认能力、不发送旧命令。主机同样拒绝无版本或版本错误的新布局请求。

### 4.2 设置目标布局

kind 为 window_layout，载荷示例：

~~~json
{
  "protocolVersion": 1,
  "action": "set",
  "requestId": "example-request-1",
  "layoutSessionId": "example-session",
  "targetEpoch": 4,
  "clientRevision": 7,
  "windowId": 123,
  "mode": "dedicated",
  "maximize": false,
  "viewport": {
    "canvasWidthPt": 390,
    "canvasHeightPt": 780,
    "devicePixelRatio": 3,
    "deviceKind": "phone"
  }
}
~~~

允许的目标组合只有 dedicated + maximize=false、original + maximize=false、original + maximize=true。dedicated 要求有效 viewport；original 不用 viewport 改电脑窗口。几何字段采用现有明确的点与像素约定，拒绝非有限值、负数和越界尺寸。

clientRevision 在当前连接内递增。相同 requestId 及相同载荷表示重试；相同 requestId 配不同载荷直接拒绝。较旧 revision 不得覆盖较新意图。幂等记录有界并随连接清理。

显式“还原窗口”使用同一个 kind，action=restore、scope=session，并携带版本、requestId、会话绑定及 revision；主机只恢复当前连接持有或尚未释放的窗口记录，不能接受任意软件或任意历史会话作为 scope。它表示用户主动要求恢复；普通 set original 和自动退出不等同于强制覆盖用户后续调整。明确还原成功后，当前软件确认状态和新版偏好设为 original + maximize=false，避免下一条状态刷新又自动应用刚退出的布局。

### 4.3 主机回报

kind 为 window_layout_state。布局实际状态只以该消息为准；保留 adapt_state 中仍有用途的其他功能字段，但移除其重复的布局状态来源。

~~~json
{
  "protocolVersion": 1,
  "requestId": "example-request-1",
  "layoutSessionId": "example-session",
  "targetEpoch": 4,
  "clientRevision": 7,
  "stateRevision": 12,
  "windowId": 123,
  "phase": "stable",
  "result": "applied",
  "effectiveMode": "dedicated",
  "maximizeActive": false,
  "ownsPlacement": true,
  "restorePending": false,
  "allowControl": true,
  "adjustable": true,
  "blockedReason": "",
  "reason": null
}
~~~

- phase：preparing / restoring / applying / stable / failed / user_overridden。
- result：pending / applied / applied_limited / rejected / superseded / failed。
- effectiveMode：dedicated / original / unknown，必须描述实际验证到的状态；恢复未完成时不能假报 original。
- maximizeActive 表示本会话已确认启用放大策略，是否拥有还原责任由 ownsPlacement 和原始基线另行判断。窗口连接前本来已经最大化，启用放大可直接确认；关闭时不能把它擅自缩回普通窗口。
- stateRevision 由主机递增。客户端忽略其他会话、其他目标代次及较旧状态，防止旧回报覆盖当前画面。
- 失败原因使用固定代码，例如 permission_denied、stale_target、unsupported_mode、fullscreen_window、window_not_resizable、restore_pending、ledger_unavailable、apply_failed、protocol_mismatch；手机映射为简短本地化文案。

macOS 的处理链必须是 dingpin_ext → handleOpenUUDingPinExtension；Windows 为 dingpin_ext → HandleDingPinExtension。新字段加入对应的载荷类型，并将相关事件纳入现有会话队列。不能仅在顶层控制事件 switch 中添加一个永远收不到的 window_layout 类型。

新版删除适配相关旧命令的外部处理分支及客户端发送代码，不保留转译层。实施时逐一核对 adapt_config、mobile_viewport、mobile_stage_fit、resize_window 和 restore_all_windows 的几何修改路径：废弃入口删除，仍有用途的调用收进同一协调器，不能留下第二个直接修改窗口的位置。原先“还原窗口”的 UI 按钮改发新版 restore 动作。仍服务于其他功能的焦点、分屏、触控和画质命令继续各司其职，但不得绕过布局协调器改动同一窗口几何。

## 5. 切换的具体执行顺序

| 切换 | 主机执行顺序 |
| --- | --- |
| 电脑布局 → 手机适配 | 检查权限及目标；如有本会话放大先恢复并验证；先落原位置台账；建立且确认虚拟屏可用；移动目标软件的受管窗口；适配手机画布；同步捕获与输入坐标；回读并确认 |
| 手机适配 → 电脑布局 | 停止自动重排；将受管窗口送回实体屏并恢复记录的尺寸及已有缩放责任；确认没有受管窗口滞留虚拟屏；按现有停用机制处理虚拟屏；同步捕获与输入坐标；确认 |
| 手机适配 → 电脑布局并放大 | 完整完成上一行的归位，再记录或继续持有原始基线，执行当前窗口放大；归位失败就停止，不能在错误屏幕上继续最大化 |
| 电脑布局 → 放大 | 在首次实际修改前持久化基线，执行放大，回读实际位置与尺寸并确认 |
| 放大 → 电脑布局 | 本会话仍持有且未被用户接管时恢复原始基线；已被用户接管则保留用户当前结果，并回报已交还电脑控制 |
| 切换目标软件或整台桌面 | 使旧目标命令失效，完成旧布局清理，再为新目标建立 targetEpoch；旧恢复完成前不让新布局与之竞争 |

同一软件多个窗口使用同一偏好，但分别持有恢复记录。手机适配可沿用当前捕获逻辑管理该软件确实需要随行的窗口和关联对话框；每个新增受管窗口移动前都要先记台账。放大只作用于当前活动窗口，不把该软件所有窗口一起铺满。无关应用和未属于本会话的窗口均不调整。

窗口大小变化后要检查拓扑、视频尺寸和输入坐标映射已同步，再将布局标记为 stable。稳定验证依据主机捕获及窗口状态；最终视觉和触控正确性另由真机验收确认。

## 6. 恢复台账与用户手动调整

恢复台账是撤销本次操作的依据，继续复用现有持久化机制，不能因为取消旧版本兼容而删除。

### 6.1 原始基线

- 以“窗口身份 + 本会话布局持有关系”记录首次修改前的原位置、尺寸和窗口状态。窗口身份至少核对 OS 窗口标识、进程、进程启动时间及应用身份；不要只相信可能复用的 windowId / HWND。
- 台账先成功落盘，再进行窗口修改。写入失败时拒绝本次操作，保留原状态。
- dedicated 和 maximize 往返切换、画布更新、重复请求，不能把中间布局或已经放大的尺寸覆盖成原始基线。完整恢复并释放持有关系后，下一次明确操作才采集新基线。
- VirtualDisplayManager 与 MobileViewportCoordinator 已有两本台账，由同一协调器明确恢复顺序和各自责任，复用 originalPhysicalFrame 及原始位置回传机制。禁止新增第三本互不关联的原位置台账，也禁止两个管理器并行各自恢复同一窗口。
- 恢复包含几何、原最小化/最大化状态以及现有已记录的字体缩放责任。本次不增加自动字体缩放策略，重试不能重复累计缩放。
- 只有回读确认恢复，或确认原窗口已经销毁，才清除对应恢复责任。身份不确定、权限缺失、写盘失败均不能伪装为完成。
- 当前只返回 Void 的 restoreWindowNowVerified 需改为返回明确的恢复结果；调用方检查成功、待恢复及失败，不能仅因方法名带 Verified 就继续下一步。

### 6.2 用户在电脑上接管

不能仅观察尺寸：用户移动、缩放、最小化、最大化窗口，都可能表示接管。排除主机程序化改动及系统尺寸约束后，才标记 userOverridden。程序化改动用请求代次与预期回读识别，不能单靠固定延时猜测。

| 情况 | 规则 |
| --- | --- |
| 实体屏上的窗口被用户手动调整 | 停止该窗口自动重排；回报 user_overridden；后续普通切换、断开及崩溃恢复不强制覆盖这次调整 |
| 用户随后又在手机上主动选择放大或手机适配 | 视为新的明确操作；以用户调整后的当前状态建立新基线，不复用已释放的旧基线 |
| 用户主动点击“还原窗口” | 可恢复本会话仍保留且身份匹配的原始记录；这是独立明确动作，才允许使用强制几何恢复策略 |
| 窗口仍滞留即将停用的虚拟屏 | 必须先安全送到可见实体屏；尽量保留用户新尺寸，不能以 userOverridden 为由把窗口留在即将消失的显示器上 |

自动恢复不能直接沿用 forceRestoreGeometry=true 的默认行为。应显式区分 automatic / explicit_restore / rescue_virtual_display 三种原因，并测试各自策略。用户接管后，已安全位于实体屏的记录退出自动恢复集合；会话结束时释放，不能在下次启动又突然拉回。

### 6.3 崩溃与显示器变化

启动时先读取恢复记录，再验证窗口身份和是否仍处于本程序上次布置的状态。身份存在歧义时不操作疑似新窗口，提示有待处理恢复项。先恢复可恢复部分，逐项 checkpoint；失败项继续保留。

外接屏消失时，优先选择当前可用实体屏，调整目标使窗口可见；不能执着于已不存在屏幕的旧坐标。确认没有相关窗口滞留后，才允许最终释放虚拟显示资源；尊重项目已有的停用及 parked 状态。

## 7. 平台实现要点

### macOS

- 从当前窗口所在显示器计算可用区域。复用 PhysicalDisplayRestoreGeometry 的坐标转换及现有屏幕选择逻辑，排除本程序虚拟屏；不要直接把 Cocoa 的 visibleFrame 当作 AX 坐标写入。
- 新的放大操作不额外沿用旧 fit 的 6pt 边距；放大目标是完整可用区域，必要的系统窗口边界差异由验证容差处理。
- 通过现有 AX 查找、位置与尺寸原语及验证方法执行。应用有限制时回读真实结果；放大到实际可达上限可回报 applied_limited，无效操作则回报不支持。
- 系统全屏窗口不自动退出全屏；提示用户先在电脑退出或使用已有明确操作。最小化、固定大小、关联 Sheet 和权限变化要单独处理。
- 虚拟屏技术可用、辅助功能权限、录屏权限和当前窗口可调整性分别判断，不能用一个始终为 true 的能力位代替。

### Windows

- 首次改变前保存完整 WINDOWPLACEMENT，并正确初始化结构长度；记录当前实际窗口与进程身份。
- 最大化使用系统最大化能力；还原使用 GetWindowPlacement / SetWindowPlacement 配对及状态回读，不用单独 SW_RESTORE 代替完整恢复。
- WINDOWPLACEMENT 的正常顶层窗口坐标通常是工作区坐标，GetWindowRect 等读取的是屏幕坐标；不得直接混用。显示器变化需要转换时，集中在一个有测试的几何函数中处理。
- 验证原本就最大化、原本最小化、跨屏、高 DPI、不同任务栏位置及高权限应用的拒绝路径。无法控制的窗口显示清楚原因，不提高进程权限来绕过限制。
- 通用恢复方法保留，旧 fit 对外路径移除；无需为新功能重命名整个现有类或顺手重构远控媒体层。
- Windows 原生编译和交互验收是本功能交付条件。本机静态检查只算前置检查，不能代替 Windows 验收。

## 8. 手机端状态与偏好

UI 分开保存 desiredLayout 和 confirmedLayout。发送后显示“正在切换”，主选项以确认状态为准；进度中可以接收新意图，但只保留最新一个，不排队重复执行每次点击。

约 5 秒未完成时提示仍在处理；约 12 秒主动请求一次主机状态。超时表示状态尚未确认，不能自行宣布已恢复或再次执行相反布局。必要重试复用同一 requestId；拿到主机实际状态后再恢复正常操作。具体阈值作为待真机调优的初值。

新版偏好的逻辑含义示例（实际存储用键中的 v1 和单一枚举值）：

~~~json
{
  "schemaVersion": 1,
  "mode": "original",
  "maximize": false
}
~~~

按当前已确认的 hostId + 稳定 appKey 保存。macOS 用 bundle ID；Windows 用现有应用目录中的稳定身份，不能用易变的窗口 ID 或标题充当软件 ID。持久化发生在明确用户选择且主机确认 applied / applied_limited 后。

采用新键空间，例如 remote.windowLayout.v1.{hostId}.{appKey}。不读取旧 use_virtual_display、snug.enabled 或 fit 组合，不迁移旧值；尚未被使用的新组合统一默认 original + maximize=false。停止相关旧键的读写，无需为本次设计另做全量偏好清理器。

权限不足、暂时只读、虚拟屏创建失败、设备能力变化，只改变当次实际可用状态，不反向覆盖已保存的新版偏好。跨软件切换时必须用新目标上下文取偏好，不能使用上一条 adapt_state 中的旧 bundleId 误存。

## 9. 失败时怎样表现

| 失败 | 主机与手机行为 |
| --- | --- |
| 虚拟屏创建失败，窗口尚未移动 | 保持并确认电脑布局，提示手机适配暂不可用；本次请求记为失败，不覆盖已有偏好 |
| 已移动部分窗口后失败 | 先尝试恢复已改变的窗口；全部确认归位后才显示已回到电脑布局 |
| 恢复失败 | 保留台账，回报 restore_pending；停止新布局修改，保留视频、诊断和明确的重试还原入口 |
| 权限被撤销或会话中断 | 撤销待执行命令，主机按持有记录清理；权限恢复后重试未完成责任 |
| 放大受到应用尺寸限制 | 回报实际可达结果和 applied_limited；手机显示“已放大到此软件允许的尺寸” |
| 窗口已关闭、进程重启或请求属于旧目标 | 拒绝旧请求；确认原窗口销毁才清除旧责任，不能把复用标识的新窗口当作原窗口操作 |
| 协议版本不一致 | 明确要求双方更新，不发送旧命令，不进入兼容界面 |

## 10. 实施批次

1. 协议与纯策略：确定新版消息、状态枚举、能力语义及共享样例，写入协议真源；删除设计中的旧版兼容与迁移要求。
2. 主机协调和恢复：先接 macOS 现有串行队列，再做 Windows 对应执行序列；补好台账、用户接管、取消和恢复失败路径。
3. 两个手机端：接同一语义的完整目标请求、状态确认、按电脑与软件的新偏好；删除旧布局发送路径及旧键依赖。
4. 原生联调：依次验证 iOS → macOS、Android → macOS、iOS → Windows、Android → Windows；完成拒绝和异常场景后再开放功能。
5. 清理与交付：核对废弃布局分支确实没有引用，完成十语种同步和相关构建；按本仓库发布规则打包。无需为设计阶段改版本或打包。

建议新增或修改的范围：

| 范围 | 主要文件或目录 |
| --- | --- |
| 协议与跨端样例 | shared/protocol/README.md、window-layout.json、window-layout-cases.json |
| macOS 主机 | CompanionController.swift、Companion/WindowLayoutCoordinator.swift、MobileViewportCoordinator.swift、VirtualDisplayManager.swift、DingPinCore/Remote 中有需要的模型和纯策略 |
| Windows 主机 | RemoteHostController.cs、Models/ProtocolModels.cs、Services/Viewport/WindowLayoutCoordinator.cs 及现有恢复实现 |
| iOS | MobileSessionViewModel.swift、DingPinLinkModels.swift、RemoteWorkspaceView.swift、现有 Core/viewport 策略和测试 |
| Android | OpenUUViewModel.kt、RemoteWorkspaceView.kt、现有 core/viewport 策略和测试 |
| 文案 | shared/i18n/mobile.json，使用 sync_i18n.py 生成资源 |

本方案不新增第三方依赖，不改 Cloud 商业能力，不修改 Tally Meeting 功能。新增 Swift 源文件时按项目约定重生 iOS 工程。

## 11. 验收标准

### 自动化与回放

| 测试组 | 必须证明的行为 |
| --- | --- |
| 协议与路由 | 新消息到达正确扩展处理器；非法组合、无效几何、版本不匹配被拒绝 |
| 队列与身份 | 快速切换只执行最终意图；旧连接、旧目标、旧状态回报无效；重复请求不重复修改或缩放 |
| 台账 | 先写盘后修改；写盘失败不动窗口；原始基线不被中间状态覆盖；失败恢复项保留 |
| 权限 | 只读、暂停、撤销授权、非活动窗口、整台桌面请求不能触发非法布局修改；已产生的清理责任仍执行 |
| 用户接管 | 移动与缩放均能被识别；自动恢复尊重接管；明确还原采用独立策略；虚拟屏救援保证可见 |
| 几何与窗口状态 | 多屏负坐标、屏幕拔除、不同缩放比、最小化与已最大化、固定大小窗口可正确处理 |
| 偏好 | 新键默认值、按电脑与软件隔离、失败不覆盖；不会读取旧键；无需任何旧版迁移测试 |
| 生命周期 | start / stop、切软件、切窗口、断连重连、强退和启动恢复中的半完成状态可恢复 |

按改动运行仓库约定的共享校验、macOS Agent 测试、iOS 首帧回放与模拟器构建、Android 单元测试与构建，以及 Windows 原生测试和构建。Windows 新增的策略测试必须接入真实运行入口，不能只写测试文件。只有实际改动传输核心时才增加对应重编和测试要求；若实施触及 Apple 共享包，补跑 Meeting 回归。

### 四条真机路径

每条路径都完成：原样 → 放大 → 关闭放大 → 断开；macOS 路径再完成手机适配的往返。验证手机画面和实际电脑窗口一致，点击位置正确，无窗口滞留不可见显示器。

至少加入：重复点击、切到另一个软件、同软件切窗口、电脑手动拖动后断开、强退主机后重启、拔掉外接屏、撤销权限及应用拒绝调整。Windows 需同时检查 DPI 与任务栏位置。

发布条件是四端所承诺能力均有对应验证证据。未完成 Windows 编译和实机验证时，可以报告设计或实现进展，不能报告整项功能已验收。新版要求同步升级，不测试也不承诺旧版配对可用。

## 12. GitHub 参考与许可

本次先核对了下列开源实现作为设计参考，没有复制代码，也不引入依赖。仓库源码与本项目约束优先，参考项目不提供本项目的远控权限、台账或会话安全保证。

- [Rectangle 的 MaximizeCalculation](https://github.com/rxhanson/Rectangle/blob/79a922da41a8ecb19c5844591e19cdd90a9fb67c/Rectangle/WindowCalculation/MaximizeCalculation.swift)：最大化以屏幕可用区域为计算目标；项目许可证为 MIT。仅借鉴几何职责分离。
- [PowerToys FancyZones 的 WindowUtils](https://github.com/microsoft/PowerToys/blob/58fd04fa9a690e18afa4c69aef8dceb9d8e58fd6/src/modules/fancyzones/FancyZonesLib/WindowUtils.cpp)：参考首次保存窗口尺寸与位置、显示器与 DPI 处理及 WINDOWPLACEMENT 使用；许可证为 MIT。本方案不照搬其窗口激活或重复调用策略。
- [微软 WINDOWPLACEMENT 官方文档源码](https://github.com/MicrosoftDocs/sdk-api/blob/docs/sdk-api-src/content/winuser/ns-winuser-windowplacement.md)：核对结构长度、showCmd 和工作区坐标规则。

若实施时实际复制任何参考代码，按相应许可证保留声明，并更新仓库 NOTICE / THIRD_PARTY_LICENSES；当前设计阶段无需增加依赖或许可文件。
