# DeepSeek 网页获取官方归档：公开接口证据与边界

核实日期：2026-11-29。仅访问公开网页/公开 JS，没有登录、提交真实凭据、读取用户聊天或调用认证导出 API。

## 当前线上官方证据

- 页面：<https://chat.deepseek.com/>。公开登录页提供手机号验证码、密码及 Apple 登录。
- 页面当前加载的主脚本：<https://fe-static.deepseek.com/chat/static/main.b2127178f0.js>
- 主脚本长度：1,670,047 bytes；SHA-256：`8ec9947ed5308332327f57ad218e71dadbb4c045fda77a1274c0efed2a3df645`。
- 以下是函数 `bG` / `bY` 的关键语义，保留原字段/路径，不是虚构的 API；没有复制整份压缩脚本。

```js
// bG：读取导出任务
http.get("/api/v0/download_export_history")
// n.data.biz_code === 1 (NO_TASK) 或 2 (EXPIRED) -> EMPTY
// biz_data.status === "INIT" -> PENDING；其他状态原样返回
// 字段：history_download_url, legacy_history_download_url, exported_at, expires_at

// bY：创建任务；每 5000 ms 在 PENDING 时轮询 bG
http.get("/api/v0/export_all")
// 顶层 code 非 0 报错；biz_code === 1 (RATE_LIMIT) 触发限频提示
// 完成时：分别下载 historyDownloadUrl 与 legacyHistoryDownloadUrl
```

官方文案明确“导出可能需要一段时间，下载链接有效期为 7 天”。当前流程不是邮件异步投递。因此网页内创建任务/轮询的路线有真实依据；**已核实接口并不等于已验收真实账户下载成功**。

鉴权也来自此公开脚本：`userToken` 由 storage handle `create("userToken", null, null)` 保存；模块 91805 用 JSON `{value, __version}` 包装，兼容旧的直接 JSON 字符串。模块 6594 默认 `withToken: true`；请求钩子附加 `Authorization: Bearer <token>`。模块 55652 定义 `x-device-id` / `x-device-model`；设备键为 `deepseek-device-id:chat`。实现仅在官方 main frame 的 JS 闭包内读取站点自己的 token/设备 ID，用于两个固定的同源导出请求；不回传原生、不打印、不读密码输入框。

## 官方格式参考（不是线上导出 API 实现）

<https://github.com/deepseek-ai/chat-demo/tree/main/src/services/chat/history>

该仓库说明 ZIP v3、`manifest.json` / `chat_session_index.json` / `chat_sessions/*.json`、消息树与正文/思考片段。其 `backup.ts` 是 IndexedDB 本地导出器，**不能拿它冒充线上登录/导出接口**。本次只复用应用已经存在的严格 v3 解析器；不改原手动 ZIP 导入策略，不抓 DOM、不拼造聊天 JSON。

## 入口与持久化

- 现 `DeepSeekImportView(onCommit:)` 顶部新增网页按钮，以 full-screen cover 呈现登录；原 ZIP 选择、本机文件夹入口不变。
- 新入口：`@MainActor DeepSeekWebImportView(onPrepared: @MainActor (DeepSeekImportResult) -> Void)`。
- 回调仅在 `DeepSeekImport.parse` 全包校验成功后返回结果，不保存会话；回到现有 `parsed` 数量预览，用户再次确认才调用原 `onCommit`。现确定性 ID 去重/不覆盖聊天逻辑不变。

## 安全/资源策略

- 独立 `WKWebsiteDataStore.nonPersistent()`，不复用默认 store、不读 native Keychain/原生 cookie store、不读密码、不上传凭据或 ZIP 给自有服务器。
- main frame 只允许精确 `https://chat.deepseek.com[:443]`；验证码 iframe 限官方 JS 中可见的 Cloudflare/hCaptcha/AWS WAF 范围。弹窗、Apple 外部授权页、未知 host、userinfo/非 HTTPS/异常端口、file/javascript/data 导航及网页下载均阻断。
- bridge 随机通道 + operation UUID，必须同时匹配当前 WebView、main frame、frameInfo 请求 URL 和 securityOrigin 的 HTTPS host/port。只接受固定状态/错误代码及有界 ZIP chunk，不桥接 token、cookie、签名 URL、服务端原文错误或 DOM。
- 导出 API `same-origin`、禁止 redirect；归档下载 `credentials: omit`、无 Authorization/device headers/referrer、禁止 redirect。下载 URL 只接受 DeepSeek 所有的 `deepseek.com`/`.deepseek.com` HTTPS 域名，不放宽到未核实的云存储域。
- API JSON 上限 64 KiB；ZIP 上限 **64 MiB，仅网页获取**；48 KiB 原始块，逐块等待原生 reply，顺序校验并写私有临时文件，不传递整包 base64。校验 Content-Length（若有）、总字节、ZIP 文件头；最终必须继续原严格 ZIP/CRC/内容校验。
- 最多等待 10 分钟；单 API 30 秒、下载 120 秒。不存在任务时仅创建一次，不循环触发限频。
- 取消/退出：中止脚本、取消网络/验证任务、停止页面、移除 bridge、替换为空文档、清理该 nonPersistent store、释放引用；临时 ZIP 删除。解析任务取消在原解析器可响应取消处退出并最终清理，不发布部分结果。

## 已做检查与未验收事项

- 本地 Node VM 完全离线桩：缺失任务创建一次→轮询→分块 ZIP、复用已有导出、未登录、官方限频、恶意下载 host、URL userinfo、超限 Content-Length，7 场景通过；没有真实网络请求。
- `Tests/DeepSeekWebImportTests.swift`：main-frame/origin/URL 白名单、桥消息字段/类型/陈旧操作/大小、磁盘顺序/截断/超限/取消清理、合成 ZIP 复用严格 v3 解析与去重、脚本安全约束。XCTest **未运行**：当前 iSH 无 Swift/iOS SDK，未跑 CI/模拟器。
- 未验收真实账户登录、验证码兼容性、实际导出 URL host/CORS、真实 ZIP、WKWebView 实机生命周期。不得把离线桩当作真实导入成功证据。
- 若官方签名 URL 位于未知第三方云域、CORS 不允许读取、必须重定向、安全挑战不接受直接 fetch 或接口改变，会明确失败并提示原官方 ZIP 手动导入；不扩大域授权、不绕验证、不伪称一键成功。
- 暂不支持 Apple 等弹窗登录；手机验证码/密码在官方页面交互输入。附件/工具/模板/未完成消息仍按原严格解析器整包拒绝，不静默丢失。
