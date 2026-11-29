# 0.5.13 前端交互修复契约

目标：发送输入和AI输出不出现瞬间空白，长对话/流式减轻重排；按用户截图让思考/搜索两颗胶囊在关闭时白/浅灰图标文字、开启时蓝色图标文字+蓝色半透明底；固定图标占位，不跳宽。保留悬浮输入卡与抽屉、头像、原有安全错误和全量上下文/Skills。

- 不删除消息、不把未完成伪完成、不把30Hz说成真机性能已证实。
- 不用 .id(revision/text/currentModel) 重建整个消息列表。同一turn稳定UUID，用户输入和assistant占位同步插入、先发布再异步编码/附件读取/网络。
- 发送期间开关可以为下一条消息预选，当前请求只用发送瞬间的 ChatOptions 快照；必须在文案或a11y说明适用于下一条。
- 思考/搜索未配置或模型不支持时置灰且不能启用。后端刷新Token/同模型目录不应清掉用户选项；仅模型实际更换/能力失去时重置必要选项。
- 联网搜索首次启用仍需明确确认可能的第三方费用；同一进程内同一模型/端点可记住确认，关闭再开不每次弹（不存Key、不跨账号/不同上游沿用同意）。
- 搜索来源仅来自接口明确的citations/annotations/sources数据，0来源不显示；不把回答里生成的普通网址当作“已搜过网页”，不写死29。
- 来源WebSource建议API: struct WebSource: Codable, Identifiable, Equatable, Sendable { let url:String; let title:String?; var id:String { url }; var host:String }; URL只允许http/https、有host、无userinfo，去重URL，最多64，不fetch正文/远程favicon。后续前端来源胶囊用本机站点首字标识+真实数量，点击sheet查看title/host并仅用户点链接打开。
- BackendChunk增加 case sources([WebSource])，ReplyStreamBuffer聚合来源，ChatMessage新增 var sources:[WebSource]? = nil（旧JSON decodeIfPresent）；来源不进入下一次模型历史，不参与requestMessages。内容/思考/状态UUID稳定。
- 字体与无障碍动态尺寸保留，正文Markdown/代码/表格/公式仍可用，异步排版只替换已完成的新结果，不清空原文字/视图。
- 版本0.5.13(20)，Bundle app.amorechat.standalone，正式www.daykai.asia；只设备Release构建+CRC/hash，不自动运行XCTest/模拟器。新测试可写但不得声称运行通过。
- 后端若做来源透传，只在内存中处理可信URL字段并随终帧返回，不日志/不新表/不上传Key经CDN，不改Skills/模型配置/计费。

分工时每个agent只修改自己声明的文件，新增测试各自命名；不得commit/push/改版本/工作流/读取凭据。