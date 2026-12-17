# Tally 的 Pi 运行组件

桌面应用通过 `@earendil-works/pi-agent-core` 和 `@earendil-works/pi-ai` 驱动对话与按需分析。每轮启动一个子进程，不依赖用户的 Pi CLI 或历史会话。窗口授权、语音转写、事件判断和记录保存由原生应用负责。

## 本地构建

在本目录使用 Node.js 24 和 npm。需要保留 optional dependencies，它们提供目标平台的 Node 二进制。

```sh
npm ci --ignore-scripts --fetch-timeout=600000
npm test
npm run build
```

`npm test` 只构建 JS 并连接本地模拟服务，无需 API Key。`npm run build` 默认构建当前桌面平台。交叉构建使用 `node build.mjs win32-x64` 或在 Mac 上使用 `node build.mjs darwin-universal`，后者需要 `lipo`。输出位于 `dist/<平台>/`，包含 `agent.mjs`、运行时和许可证。升级 Node 时同步检查 `NODE-LICENSE.txt`，Windows 的二进制包不附带该文件。

Mac 打包脚本将 Node 签名为 `Contents/MacOS/TallyPi`，脚本位于 `Contents/Resources/Pi/`。直接调试未打包的 SwiftPM 程序前，先构建本机架构。Windows 使用程序目录下的 `Pi/node.exe` 和 `Pi/agent.mjs`。

## 调用约定

标准输入输出每行一条 JSON。宿主首行指定模型服务、提示、历史、可选图片、当次允许查询的工具和凭据。支持 OpenAI 兼容接口、Ollama、Anthropic 和 Mac 原生模型回调。`delta` 为回答片段，`native` 请求宿主调用本地模型，`tool` 由宿主核对名称和权限后按调用 ID 返回结果。`done` 或 `error` 结束本轮。默认不提供任何工具；不内置 Shell、点击或文件写入工具。

每轮最多 4 次模型请求、8 次工具查询，进程时限 120 秒。若首次图像请求返回 400 或 422 且尚无输出或工具调用，仅去掉图片重试同一模型。错误响应不透传服务端的原始正文。
