# 0.5.15（22）消息操作契约

仅iOS客户端，当前基线 de8c855 / remote74d56b9b。用户要求：中止/失败未完成回复提供继续；长按自己消息有重新执行；可选择部分文字复制。保留当前测量式VStack/ScrollPosition和有限后台租约，CDN `https://www.daykai.asia` 不改，源站不保存聊天。

## Controller公共接口

- `func canContinueResponse(_ replyID: UUID) -> Bool`：当前会话最后一条assistant且failed，之前确有user；生成/loading/import/attaching期间或backend未ready禁止。不要对完整成功回复显示继续。
- `func continueResponse(_ replyID: UUID)`：仅显式点击后启动新请求；不恢复断开的HTTP流、不自动重发。保留原reply ID/createdAt/正文/来源/思考，status改streaming并清本次failureReason。若已有有效正文，请求历史含该partial assistant再附加仅请求副本的user说明“请接着上一条未完成的回复继续，只补充后续内容，不要重复已输出的部分。”；空正文则按原user重新请求。不把合成续写说明伪装成用户本机发言，不丢旧上下文。新delta追加到原正文；最终全文包含旧prefix。仍按真实完成/失败分类。
- `func canReexecuteMessage(_ messageID: UUID) -> Bool`：当前会话合法user且有正文/附件，后台/流式/导入/loading状态安全guard与continue一致。
- `func reexecuteMessage(_ messageID: UUID)`：不删除或覆盖原来的后续对话。同步当前draft，创建本机新会话分支，复制源历史至选定user（含附件，消息分配新UUID、不改旧session/profile/Key）；新branch追加assistant占位并开始同一正常请求流程，选当前模型/当前options。旧草稿/历史保留，branch不带后面的回答。显式点击才生成，禁止自动重试。
- 分支共享本机附件文件时，delete/session deleteAll/deleteFrom/removeAttachment等清理必须只删除所有存活messages和实际draft都不引用的文件；不能删掉原会话还使用的附件。不新增服务器存储。
- 给startResponse增加可选requestHistory副本参数；默认沿用sessions.dropLast，续写使用override。ReplyStreamBuffer支持initialAnswer/initialSources确保完成全文及引用不丢；按streamIdentity/租约identity防旧回调污染。

## UI

- 每个失败assistant可见失败原因和“继续”按钮，只有最新failed且当前后端ready时启用（历史失败可以不显示继续，避免前后文重写）。按钮位于消息旁，不恢复全局请求失败横幅。不把blocked/filter/tool错误说成一定可恢复，UI提示新的模型请求可能产生用量。
- 自己消息长按菜单有重新执行；不执行删除或自动发送。重新执行建立新branch，通过sheet/提示表明原会话保留。
- 两种消息的长按菜单都有“选择文本”，打开 `MessageTextSelectionView(text:String,title:String)` 原生非编辑UITextView选择页；全文在同一textview可以跨段落/代码拖选，工具栏“复制所选”“全选”“完成”。只有主动复制才写clipboard，无选区不能假装复制全部。保留原“复制文本”全量快捷项。原气泡textSelection可保留但避免新长按gesture互抢。
- Reasoning可加单独“选择思考文本”入口，禁止网络抓取/HTML。

## 验证

v0.5.15(22)、Bundle不变，CDN不改；仅设备Release编译打包CRC/sha核验，新增XCTest合成断言可以写但不执行模拟器/XCTest，不声称真机选择体验已验收。不读取用户聊天或凭据、不调用真实AI、不部署后端。