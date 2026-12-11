# iOS Operit 主题保存路径修复

基线：951f64f（已交付 0.5.49 / 61）。本次仅修复本机主题目录校验，并添加存储注入测试接缝及专门回归测试；未修改版本、project、workflow、UI、summary、后端或压缩功能，未 push、触发 CI 或运行本机 Xcode。

根因证据：编辑器“保存并应用”调用 ThemeManager.applyTarget → applyDocument → ThemeLocalStore.save → write → checkedDirectory。原 checkedDirectory 从 accounts/anonymous.json 的父目录一直检查到 /，任何祖先 symlink 都抛 ThemeLocalError.unsafeFile，正是用户看到的“主题本机文件不可用或路径不安全”。纯色文档也必经此写盘路径；imageData/ownedURL 也复用同一检查。代码上可确定 /var → /private/var 等系统别名会被该分支误拒绝；本环境未运行真实 iOS 设备，不能声称已真机复现。未发现保存成功前删除 staged 资源或错误账号切换是此错误字符串的直接来源。

修法：默认 store 只将 OS 提供的 NSHomeDirectory 作为可信容器锚点，解析其系统祖先别名，再将 Application Support 的原始相对组件拼接到规范化容器。绝不对 store 根或其后代调用 resolvingSymlinksInPath/standardizedFileURL；逐段检查从目标目录到容器锚点，继续拒绝根、Library 中间层、scopes、accounts、images、owned 及文件自身的链接。越过锚点或含 . / .. 的注入根拒绝访问。原 init(root:) 保持严格祖先校验；新增 trustedContainer 仅供显式注入合成可信容器。原 UUID 引用、大小/扩展名/图片格式校验、原子写盘和文件保护保持不变。

ThemeManager 仅新增 internal init(store:account:) 测试接缝，使用独立存储且不访问真实 API、账户或迁移。原应用流程仍先保存成功才修改已应用文档、清空 draft；失败返回 false。编辑器成功判断、草稿和 staged 清理代码未改。

新增 Tests/ThemeLocalStoreTests.swift，共 7 项测试：

- 合成 /var → private/var 父别名，首次创建不存在的 Application Support，纯色 save/state/apply/reload；同一路径不显式信任容器时仍拒绝。
- JPEG image 保存读取、owned PNG/font/video 字节与引用、apply/reload，以及保存后 staged 清理不误删已应用资源。font/video 为存储层合成字节，不宣称验证媒体解码。
- 首次账号 scope 创建、账号隔离、错误 scope 拒绝与共享 catalogue 读取。
- root、owned、images、accounts、scopes 及中间目录链接逃逸：初始化前后插入均拒绝，外部目录不写入。
- 注入根链接、文件自身链接、锚点外路径拒绝，外部原文件不变。
- 合法旧 owned 引用可应用；非法与缺失 owned/local 引用不得默默应用成功，已应用主题、持久化草稿及原文件保留。
- accounts 被替换成链接导致实际写盘失败时，返回 false 并报告 unsafeFile，应用主题、内存草稿、原持久文件和 staged 文件保留。

验证：git diff --check 通过；tree-sitter-swift 对两份修改源码及新增测试的静态语法解析无 ERROR/missing 节点。当前 Alpine 环境无 swift/swiftc/Xcode，因此上述 XCTest 尚未编译执行，不将静态解析计为运行测试通过。待主 agent 的 CI 编译并运行新增 ThemeLocalStoreTests 与既有 OperitThemeTests，并在真实 iOS Application Support 路径上验证纯色及带资源“保存并应用”。
