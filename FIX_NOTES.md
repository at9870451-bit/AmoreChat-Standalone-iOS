## fix59（0.7.6 build129）
- 抽屉右侧聊天卡恢复主题背景：卡片自带不透明 ThemeCanvas（粉波点/纯黑），圆角描边+阴影加强，露出18%完整成卡。未真编译。

## fix58（0.7.5 build128）
- 底部附件面板改圆角矩形半径24（展开不再大椭圆），三瓷砖圆角18高76等分，X/麦克风留在输入行内，展开时隐藏像素小人；助手气泡左内边距14、去掉重复波浪挂件、挂件内移不压字不裁切。只改视觉布局，未真编译。

## fix57（0.7.4 build127）
- DeepSeek 纯黑视觉修：设置页去掉顶部 logo（右上融合鲸鱼横幅+标题旁波浪 motif），标题居中、顶部空白压缩；小手机图标底 #232946/蓝灰、图标白/亮蓝；抽屉选中项白字；底部 tab 未选中提亮 #C7D4FF。只改视觉，未改功能后端。未真编译。

## fix56（0.7.3 build126）
- 会话空状态、设置横幅、主题中心 logo 换 AmoreChat 融合图（蓝鲸+蜜桃爱心，透明底 amore_whale_fusion，WhaleMark 改图片）。未真编译。

## fix55（0.7.2 build125）
- 默认主题改为 DeepSeek · 纯黑（amore-deepseek，-17）：背景纯黑 #000000、卡片 #1A1A1A、输入栏 #1F1F1F、白字、强调蓝 #4D6BFE；蜜桃云朵保留可选。
- 会话空状态 logo 改蓝色鲸鱼矢量（WhaleMark #4D6BFE，居中）。未真编译。

## fix54（0.7.1 build124，基线 fix53 的 GLKView 画布恢复版）
- 按《花田长街》V7 从建模参数生成原生共享场景，四栋房子、80 垄、8 种四期作物和 5 种动物；同伴实际到场执行任务。新增统一相机、碰撞、动画、短句过滤、v3 存档。详见根目录 AVENUE.md。
- Swift 只接入现有模型、人设、语音和平台窗口/交互；右滑右转，上滑抬头，底栏避开两侧控件并跟随键盘。保留手动临时签名、屏幕时间权限和 4 个扩展。
- 已做本机 C++ 编译、实际离屏绘制和逻辑回归；未跑 Xcode 整包和真机，未测真实帧率。先备份旧档和安装包、小范围安装验收。

## fix53 (0.7.0 build123，基线 fix52 0.6.9 build122，用户实测农场整屏白只有 HUD、不自动横屏)
- 白屏根因（确切代码问题）：`PeachFarmGLView` 设了 `GLKView.enableSetNeedsDisplay=false` 却没有 GLKViewController 也没有 CADisplayLink 逐帧调 `display()`，注释误以为关掉即持续渲染——draw 回调根本不持续跑，首帧还可能在 `session.start()` 前被 guard 挡掉，连清屏都没发生，SwiftUI 白底透出=整屏白只有 HUD。修：Coordinator 持 CADisplayLink（ProMotion 120Hz、.common 模式）逐帧 `display()`，进后台暂停/回前台恢复，离屏 dismantle 注销；drawable 尺寸改用 `drawableWidth/Height` 实测值；底色给天空色，首帧前也不白。
- 横屏根因：生成的 Info.plist 缺 `UISupportedInterfaceOrientations`（只有 project.yml 的 INFOPLIST_KEY，与显式 info 文件并存时不进 Info.plist）且无人请求旋转。修：Info.plist 与 project.yml info.properties 双写竖+左右横；新增 `OrientationLock`（默认竖屏）+ AppDelegate `supportedInterfaceOrientationsFor` 动态掩码；进农场 `requestGeometryUpdate(.iOS(interfaceOrientations:.landscape))`（iOS16+，呈现动画后 450ms 补一次、已退出不补）自动横屏全屏，旧系统 KVC+attemptRotation 兼容路径保留（部署目标 iOS18 实际走不到）；退出/消失恢复竖屏。状态栏隐藏 + Home 指示条隐藏，底部 tab 在 fullScreenCover 下天然被盖。
- 渲染降级与自检（共享 C++ 核心工程内副本，安卓同步清单见下）：着色器编译/链接一律查状态+日志（此前不查，挂了静默白屏）；上下文真版本以 GL_VERSION 判定，ES3 着色器失败自动回退 GLSL ES 1.00 着色器（主/深度/天空三套，属性位置链接前钉死），宿主只给 ES2 上下文时走无 VAO 逐帧属性绑定+16 位深度阴影+不调 glDrawBuffers/glReadBuffer；阴影关时绑 1x1 白纹理防采样未完整深度纹理；程序全挂仍每帧清天空色。新增 C API `pf_gl_last_error`/`pf_gl_frames_drawn`，桥 `renderError`/`framesDrawn`，宿主挂载 2 秒自检（帧数=0/降级/错误都在 HUD 顶部诊断条明示）。ES3 深度片元补 out 变量（部分驱动拒无输出片元）。
- HUD 横屏安全区：气泡投影改全屏坐标（安全区边距加回，横屏侧边刘海/灵动岛不再错位）；HUD 在安全区内，横屏摇杆 104/动作钮 76/输入框限宽 560，打字时收起摇杆动作钮不挤键盘。
- 核心改动清单（供安卓同步）：farm_render_gl.cpp（ES1.00 三套着色器、编译链接检查、GL_VERSION 判定、VAO/无 VAO 双绑定、阴影 ES2 分支、dummy 纹理、全挂清屏、前 3 帧 glGetError/几何非空自检、pf_gl_last_error/pf_gl_frames_drawn）、farm_render_gl.h（es3_/degraded_/framesDrawn_/lastError_）、farm_core.h（两新 C API 声明）；farm_core.cpp/farm_geometry 未动。iOS 宿主：PeachFarmView.swift、Core/OrientationLock.swift（新）、BackgroundRefreshCoordinator.swift（AppDelegate 掩码）、PeachFarmBridge.h/.mm（renderError/framesDrawn）、Info.plist、project.yml、workflow 产物名、PeachFarmTests 新增方向锁单测。版本号 0.7.0 build123（五 target+产物名），手动签名/family-controls 未动，未改后端/GitHub。
- 验证：C++ 核心本机 g++ -std=c++17 -Wall -Wextra 无警告编译；无头自测（静态 155610 顶点/动态 19185/发光 648、推进 10 秒、存档往返、C API）ALL PASS；假 GLES 驱动渲染自测三档全过——ES3 正常（5 帧 30 次 draw、提交 1751390 顶点、每帧清屏、无诊断）、ES3 着色器被拒自动回退 ES1.00（照常出帧+诊断明示）、ES2 上下文（零 VAO 调用、照常出帧）；12 套着色器静态检查（ES3 #version 首行、ES2 无 layout/texture()/in-out、大括号平衡；本机无 glslangValidator，未做真 GLSL 编译）；桥符号与 pf_* C API 21/21 对齐；Info.plist plistlib 解析、project.yml YAML 解析、Swift 括号平衡。未真编译（无 Xcode/Swift 工具链），新增单测未运行。先小范围装机再推 1200 人，旧包保留回退。重点验：进农场自动横屏且 3D 画出来（不再白屏）、退出恢复竖屏、摇杆/动作/输入框横屏位置、TA 气泡不横向错位、打字键盘不挤控件、后台切回不崩、HUD 顶部无诊断条（有则截图诊断原文）。
## fix52 (0.6.9 build122，基线 fix51 0.6.8 build121)
- C++ 下沉剩余项（共享核心 amore_core 工程内副本 AmoreChat/AmoreCpp/：以安卓路 fix39 共享核心为逐字基底——含其 JSON 协议 API amore_markdown_split/latex_prepare/import_split、amore_history_search/recall、amore_memory_extract/recall/build/worldbook——再纯追加 iOS 语义增量段，diff 相对共享核心为纯增量供协调者同步；同名四项加 _ios 后缀避签名冲突。桥 AmoreCoreBridge 新增 14 方法、Swift 包装 AmoreCore extension，宿主失败自动回退原 Swift 实现，原实现全部保留，UI 不变，手动签名与 family-controls/App Group 配置未动）：1) Markdown 切分——MessageRenderPipeline 结构切分（代码围栏/表格/公式块/图片/空白/maxBlocks 余量/tableCellLimit）下沉 amore_markdown_split_ios，MathMarkup 公式 MathML 生成/样式段解析/行内公式判定下沉 amore_markdown_math_html/styled/contains_inline_math，AttributedString 组装/颜色字号/高亮配色留宿主；2) 历史搜索——HistorySearchView.lookup 下沉 amore_history_search_ios（大小写+变音符不敏感、每会话最后命中消息、标题命中、前24/后110字形簇摘录、上限200）；3) 记忆网召回主路径切 C++——长期记忆召回 amore_memory_recall_ios（整词+中文二元组 topics 分词、子串匹配打分、当前会话-1、扫描上限300万字节）、建图+子图召回注入合并 amore_memory_graph_build/graph_prompt（topics 图召回：相关性=权重+label命中20+detail含topic8+人设/我5，前18节点/前24边/截1600字）、统一 topics amore_memory_topics、关键记忆条提取 amore_memory_extract_ios、世界书触发选择 amore_memory_worldbook_select，注入行为与原 iOS 等价；4) 审计一并下沉——代码高亮正则区间 amore_highlight_ranges、可见消息行窗口 amore_window_range（只预取本地页成本保探针上限）、可见文本字节窗口 amore_window_page（核心+包装已备，主路径因桥全量拷贝抵消有界分页收益暂不切）。内部线路切换/模型调用/TTS/账号留宿主不绕过。版本号 0.6.9 build122（project.yml 五 target + workflow 产物名），未改 GitHub 仓库未推代码，后端未动。
- 验证：C++ 核心本机 g++ -std=c++17 -Wall -Wextra 编译无警告；共享核心自测（tests/selftest.cpp 对合并后副本）ALL PASS；iOS 增量无头自测 59/59；与原算法 Python 参考实现随机金标对比逐项一致（Markdown 切分 fuzz 800 组、召回/历史/窗口/topics fuzz 约 900 组、记忆图建图+召回 fuzz 150 组，含 emoji/未闭合围栏/变音符/空输入/maxBlocks 边界）；Swift/ObjC 静态核对（桥声明/实现/Swift 调用逐一对、核心声明/定义符号 34/34、project.yml YAML 解析与版本/签名/family-controls 核对、diff 范围仅 17 文件）。未真编译（无 Xcode/Swift 工具链），新增 AmoreCoreTests fix52 单测未运行。先小范围装机再推 1200 人，旧包保留回退。重点验：XcodeGen 生成工程能编过（桥接头/C++17）、长消息 Markdown/表格/公式/图片渲染与流式、历史搜索摘录、记忆注入（长期记忆+记忆网+世界书）内容与 fix51 一致、代码高亮颜色、农场与锁手机不受影响。

## fix51 (0.6.8 build121，基线 fix50 0.6.7 build120)
- C++ 下沉三项（新建共享核心 amore_core，与农场核心并列、与安卓 fix38 同一份源码，工程内副本 AmoreChat/AmoreCpp/ 逐文件一致，Objective-C++ 桥 AmoreCoreBridge + Swift 包装 AmoreCore.swift，桥接头新增导入）：A) Token 估算——estimatedTokens 单条与 estimatedTokens(in:) 全部文本一次批量跨桥（UTF-16 单位、CJK 1.5，与原公式逐项一致；容量截断 fitToCapacity 只有安卓有、iOS 无此函数，plan 边界/触发仍宿主）；B) 标记剥离——AppLockMarker decided/strip/stripStreaming（独立行 [[锁手机]]、围栏内不算决定、固定 10 分钟，语义不变）、摘要 clean（小写 <think> 成对剥离、未闭合不剥，与原正则一致）；C) ZIP JSON 转义字节环（ZIPWireBody 整块转义+跨块 UTF-8 校验，iOS 线格式 \b\f 短形式逐字节不变）+ CRC32 slicing-by-8（DeepSeekImportZIP 校验），inflate 与路径校验留宿主。记忆网双端语义已漂移（安卓 bigrams 重叠 vs iOS topics），本轮只在核心实现共用原语，宿主主路径不切换、注入行为不变，待用户定版（或以安卓语义为准）再接。宿主调用 C++ 失败自动回退原 Swift 实现，原实现全部保留；不改 UI。明确不下沉：线路切换/模型调用/账号/TTS、AES-GCM、SHA256、图片解码、存档 JSON、主题粒子；Markdown 切分/历史搜索本轮未做。版本号 0.6.8 build121（project.yml 五 target + workflow 产物名），手动签名不变，未改 GitHub 仓库未推代码。
- 验证：C++ 核心本机 g++ -std=c++17 编译+无头自测 ALL PASS；与原算法参考实现随机金标对比逐项一致（标记/标签 fuzz 600 组、转义双 mode 各 200 组、CRC 分块 200 组、fit 500 组，含 emoji/未闭合/超长/空输入）；Swift/ObjC 静态核对（桥方法签名与 Swift 调用逐一对、diff 范围/括号、project.yml 版本）。未真编译（无 Xcode/Swift 工具链），新增 AmoreCoreTests 单测未运行。先小范围装机再推 1200 人，旧包保留回退。重点验：XcodeGen 生成工程能编过（桥接头/C++17）、长对话摘要触发、AI 决定锁标记剥离与流式不闪、ZIP 附件发送分段与导入校验、农场不受影响。

## fix50 (0.6.7 build120，基线 fix49 0.6.6 build119)
- 蜜桃农场改同一 C++17 共享核心 + Swift 薄壳（用户「用c++实现」「能用c++就用」「app里面的功能比如内部线路切换等」）：游戏逻辑/渲染/几何/动画/碰撞寻路/粒子/昼夜/存档序列化/AI 角色状态机/气泡投影排队全在 `AmoreChat/PeachFarmCpp/farm_core|farm_geometry|farm_render_gl`（与 `~/workspace/peachfarm-cpp-core` 逐文件一致、与安卓 fix37 同一份源码，核心逻辑未改）；旧 Swift `PeachFarmEngine/PeachFarmScene/PeachFarmModels` 已删除，无双份逻辑。Swift 只留宿主必须部分：小手机入口/全屏容器、触摸转发（摇杆/拖动转视角）、HUD 与 TA 头顶气泡原生 SwiftUI 渲染（跟随 C++ 投影坐标）、App 内部服务调用；存档序列化在 C++、宿主只按人设落盘（键不变 `amore.peachFarm.native.v2.<人设id>`，fix49 Swift 存档首次进时一次性迁移成核心 v2：金币/天数/时刻/田地葡萄/库存/位置/衣服/电视衣柜带过去，小麦->玉米、胡萝卜->向日葵；更旧 WebView 档核心只继承金币/天数）。
- 渲染选型 C++ OpenGL ES 3.0 经 GLKView/EAGLContext 接入（与安卓同一渲染代码：方向光+1024 阴影 PCF、昼夜天空雾、粒子）：Retina nativeScale 全分辨率 + MSAA 4x + preferredFramesPerSecond 120，C++ 帧率自适应降档（1/0.85/0.7）时宿主调 contentScaleFactor 保流畅。风险写清：OpenGLES 与 GLKit 已被 Apple 弃用（deprecated）但仍可用未移除，当前系统 EAGLContext OpenGLES3 可正常创建渲染，短期风险低；未来大版本若移除需把核心渲染层换 Metal 后端（逻辑/几何/状态机不受影响）。备选 SceneKit 适配层要在 Swift 重写场景同步等于双份渲染逻辑，故不选。桥接选 Objective-C++ 桥（`PeachFarmBridge.h/.mm` + `AmoreChat-Bridging-Header.h`）而非 Swift C++ interop（需工程级开关波及全工程），pf_* C API 逐一转发（pf_update 为无头自测用、不桥，iOS 推进在 pf_gl_draw_frame 内）；`PeachFarmCpp/GLES3/gl3.h` 垫片把核心的 `<GLES3/gl3.h>` 转发到 iOS `<OpenGLES/ES3/gl.h>`，核心源码逐字不变。project.yml 主 target 加 OpenGLES/GLKit 依赖、CLANG_CXX gnu++17/libc++、桥接头与 HEADER_SEARCH_PATHS，手动签名保留；版本号 0.6.7 build120（五 target + workflow 产物名）。
- AI 全走 App 内部已有功能：决策走 `ChatController.structuredReply` 现有管线（内部线路切换：当前线路未出字遇网络/5xx/上游忙自动切候选域名最多 2 次、已输出不重试，见 OpenAICompatibleBackend；当前人设与记忆经 `AICustomize.personaSystemPrompt` 注入；后端下发模型、账号防掉、模型互斥门同主聊天），游戏层不另写模型请求、不写死接口/密钥、不绕过线路切换；触发只有进农场/玩家发消息/走近 TA/45-90 秒定时，决策结果（say/action/moveTo）经命令队列下发 C++ 状态机，失败不写假台词。TTS 人设音色 + 人设语音开关（关语音只气泡、全局不能覆盖，失败降级本地朗读同 fix49）。
- 玩法全保留（核心即安卓 fix37 已用玩法）：双视角横竖屏（斜45环绕/第一人称转头）、鸡羊狗牛猫、家里只有床/沙发/衣柜/电视四件家具、葡萄架带架、房子不透明、AI 接管 TA 头顶气泡+语音、输入框对话、存档按人设；另有金币任务（收获/收集达标奖金）。与 fix49 差异：作物表换核心的草莓/玉米/向日葵/桃子/葡萄、种子改右下按钮循环切换（无选种弹窗）、衣柜打开即换装（无选衣弹窗）、无精力/天气/点地面移动（核心无此三项）、一天约 8 分钟。
- 验证：C++ 核心用工程内副本本机 g++ -std=c++17 编译 + 无头自测（复用核心 tests，ALL PASS，静态 155610 顶点）；另写迁移存档喂 pf_load_save 回读核对通过；桥接符号与 C API 逐一核对（19 个 API 中 18 个桥接、pf_update 注明不桥）；Swift 静态核对（括号平衡、宿主引用符号均存在、旧引擎符号无残留、入口签名不变）；project.yml YAML 解析与版本/签名核对。未真编译（无 Xcode/Swift 工具链），单测未运行（PeachFarmTests 重写：按人设存档、fix49 迁移、旧档透传、决策解析）。先小范围装机再推 1200 人，旧包保留回退。重点验：XcodeGen 生成工程能编过（桥接头/C++17/OpenGLES 链接）、进农场画面清晰不糊（全分辨率/MSAA/120Hz）、横竖屏、双视角、摇杆移动、种田浇水收获、葡萄架、蛋奶毛收集、狗猫跟随、进屋四件家具、TA 气泡跟随头部、跟 TA 说话真回复做动作、线路故障时自动切候选、人设关语音只气泡、fix49 存档迁移后金币田地还在且换人设不串档、夜里路灯窗光、帧率发热与自适应降档。

## fix49 (0.6.6 build119，基线 fix48 0.6.5 build118，用户已编译装机验证)
- 蜜桃农场改原生 3D（用户反馈 WebView 版画面糊）：移除 WKWebView 农场、JS 桥与打包的 `AmoreChat/Resources/PeachFarm.html`（project.yml 同步删 resources 引用），小手机「蜜桃农场」入口不变，点开原生全屏游戏、退出回小手机，无双入口。选型 SceneKit 而非 RealityKit：程序化建模（零外部模型/贴图文件，贴图运行时 CoreGraphics 生成）、MSAA 4x、Retina nativeScale 全分辨率、preferredFramesPerSecond 120（ProMotion）、PBR 材质（physicallyBased+粗糙度/金属度）、方向光动态阴影（2048 阴影图+3 级联）+昼夜光色/路灯/窗光/星月、HDR+自动曝光，集成与编译风险远低于 RealityKit 自定义网格；持续掉帧自动降阴影/渲染分辨率保流畅（MSAA 保留）。
- 玩法（参考 PeachFarm-Avenue-v7 花田长街布局原生重写）：后方四栋建筑（花店/蜜桃小屋/面包房/杂货铺）沿横街、前方两排田 12 块、左侧葡萄架 4 株（葡萄带架）、畜栏、池塘、花田、路灯长椅。斜45度（俯角固定45°、拖动环绕、双指缩放、点地面走过去）+第一人称（拖动转头）双视角，摇杆移动，横竖屏。种田：选种子（小麦/胡萝卜/草莓/桃子）→浇水→四阶段生长→收获卖金币记库存；葡萄单独上架。鸡/羊/牛产蛋/羊毛/牛奶收集、喂食加速，狗猫跟随可摸。进蜜桃小屋是真不透明室内，只有床（睡觉到次日清晨回精力）/沙发（坐）/衣柜（开门换衣服）/电视（开关、画面发光）四件家具。昼夜约10分钟一天、晴/多云/小雨（下雨自动浇水）、精力消耗。
- AI 接管保留：复用现有管线（AICustomize.personaSystemPrompt 当前人设 + ChatController.structuredReply 当前线路），触发只有进农场、玩家发消息、走近 TA、45–90 秒定时，失败不发假台词、TA 自主种地/喂动物/回家/坐/睡/跟随兜底；给模型的状态换成原生农场真实状态（天数时刻天气金币田地产物 TA 动作是否在身边）。头顶气泡原生 SwiftUI 渲染、按 TA 头部 3D 投影跟随；输入框跟 TA 说话；TTS 人设音色朗读、人设关主动语音只气泡全局不能覆盖、失败降级本地朗读（与 fix48 同口径），说话时嘴型动画。
- 存档原生持久化按人设分开（UserDefaults `amore.peachFarm.native.v2.<人设id>`，金币/天数/时刻/精力/田地葡萄进度/库存/位置/衣服/电视衣柜/产物计时，离线生长上限2小时、产物封顶3份，解码容错加字段不丢档）；首次进原生版继承旧 WebView 存档的金币/天数。版本号 0.6.6 build119（project.yml 五个 target + workflow 产物名），保留 fix47 手动签名设置，未改其他页面，未改 GitHub 仓库未推代码。
- 新增 PeachFarmModels/PeachFarmScene/PeachFarmEngine 三文件，PeachFarmTests 重写（按人设存档、旧档继承、作物生长阶段、离线封顶、昼夜、决策解析）。未真编译（无 Xcode/Swift 工具链），单测未运行；静态检查：括号平衡、Farm*/PeachFarm* 符号交叉引用、world 字段引用、AI/TTS 与 fix48 已编译版 diff 仅状态来源差异。先小范围装机再推 1200 人，旧包保留回退。重点验：入口进农场不糊（Retina/MSAA）、横竖屏、斜45/第一人称切换、摇杆与点地面移动、种田浇水收获全流程、葡萄架、蛋奶毛收集、狗猫跟随、进屋四件家具逐个、睡觉到天亮、TA 气泡跟随头部位置、跟 TA 说话真回复做动作、人设关语音只气泡、杀 App 重进存档还在且换人设不串档、夜里路灯窗光、帧率与发热（掉帧应自动降画质并提示）。

## fix48 (0.6.5 build118，基线 fix46 0.6.3 build116 + fix47 手动签名 CODE_SIGN_STYLE=Manual)
- 蜜桃农场接进小手机：我的小手机桌面新增「蜜桃农场」图标，点开全屏 WKWebView 游戏页（不套导航栏/滚动容器，左上角原生关闭按钮 + 游戏内退出都回小手机桌面）；横竖屏靠现有 UISupportedInterfaceOrientations（竖屏+左右横屏）支持。游戏离线加载打包资源 `AmoreChat/Resources/PeachFarm.html`（project.yml 主 target resources 显式引用，sources 排除该文件防重复；文件由 PeachFarm-Bridge.html 拷入），导航只放行 file/about/data/blob，外链不跳出。只加农场，未改其他页面。
- 桥协议：JS->Native 走 WKScriptMessageHandler `amoreFarm`（ready/playerMessage/playerNearTA/taState/save/exit）；Native->JS 走 `window.AmoreFarm.receive(obj)`（init{taName,taColor,save}/say/moveTo/action{farm|feed|home|sit|sleep|follow|idle}/voiceState{speaking}），ready 前命令排队、init 后补发。taName 用当前人设名，taColor 按人设 id 稳定取蜜桃系色；save 事件落 UserDefaults（对象/字符串/数字原类型存），init 原样下发、无存档下发 null。
- AI 接管：走现有管线（AICustomize.personaSystemPrompt 当前人设 + ChatController.structuredReply 当前线路/模型，与自主模式/仿微信同一通道和模型互斥门）。触发只有进农场、playerMessage、playerNearTA 进入、45–90 秒随机定时，不每帧调；给模型农场状态（taState 的天数/金币/动作/位置）+ 是否在身边 + 最近农场对话，要求只输出 JSON {say,action}（可带 x/z 下发 moveTo），纯文本回复整段当 say，非法 action 丢弃。playerMessage 必须真回复（在途时排队补跑、失败重试一次），失败不发假台词、TA 保持游戏内自主，玩家消息两次失败出原生小提示；决策期间切人设丢弃旧回复。非玩家触发在主聊天忙/刚决策 20 秒内跳过防抢模型。
- 语音：say 气泡必发；朗读只在当前人设「主动语音」开时才走人设音色 TTS（BackendExtrasClient.synthesizeSpeech + VoicePlayer），人设关语音只气泡、全局开关不能覆盖；TTS 失败降级本地朗读（SpeechReader，受本地朗读静音开关约束）。同时只播一条、新 say 打断旧的，播放开始/结束回 voiceState，退出农场停语音/定时/决策并摘 handler。
- 新增 PeachFarmTests（存档往返、决策 JSON/纯文本/非法 action 解析）。未真编译（无 Xcode/Swift 工具链），单测未运行；先小范围装机再推 1200 人，旧包保留回退。重点验：桌面图标进农场全屏、横竖屏、退出回桌面、存档杀 App 重进还在、跟 TA 说话真回复且 TA 做动作、走近 TA 有反应、定时 TA 自己说话干活、人设关主动语音只气泡不朗读/开语音朗读且嘴型状态回传、模型未就绪时不编台词。

## fix43 (0.6.0 build113，基线 fix41 用户上传源码)
- 苹果屏幕时间真锁其他 App（FamilyControls+ManagedSettings，按青柠机截图同款）：人设页新增「授权屏幕时间」按钮（.individual 本机授权，系统弹窗 Face ID/密码确认，设置出现「屏幕时间访问限制」开关）与锁定期白名单选择器（FamilyActivityPicker，默认盾全部其他应用+全部网站类别，白名单例外，电话/设置等系统应用本就盾不了）。打开「给 AI 锁手机权利」只是授权不上盾；只有 AI 自己决定锁（独立行标记）才出锁卡并上盾，解锁/到期/关授权/删人设立即清盾，杀 App 重开恢复锁并重上盾。
- 锁屏自定义文案：新增 ShieldConfiguration 扩展（深色底、锁图标、「<人设> 已锁定 iOS 应用」、AI 真写惩罚标题+正文、青色「回到桌面」），文案经 App Group 传递、AI 文案生成后更新；ShieldAction 扩展处理「回到桌面」关闭被盾应用；DeviceActivityMonitor 扩展到期清盾兜底（主 App 被杀也能解，区间至少 15 分钟的系统限制与退回方案见 docs/screen-time-lock/README.md）。
- entitlements：主 App 与三个扩展都带 com.apple.developer.family-controls + App Group group.app.amorechat.standalone，project.yml 已配四个 target 与 entitlements 路径；签名描述文件必须真含 family-controls、扩展不能被签名工具移除，写清在 docs/screen-time-lock/README.md。未授权/签名没带权限时只锁 AmoreChat 内锁卡并在人设页显示原因，不假装锁了其他 App。新增 Fix43Tests（上盾判定/锁屏文案）。
- 未真编译（无 Xcode），单测未运行；先小范围装机再推 1200 人，旧包保留回退。重点验：签名带 family-controls 后授权弹窗与设置开关、AI 决定锁后打开微信出自定义锁屏卡、回到桌面、AmoreChat 本身不被盾、白名单应用可用、10 分钟到期自动解、关授权立即解。

## fix41 (0.5.98 build111，基线 fix40)
- 记忆网改案件关系图风格（按用户图）：深色底（#232b36）、顶部居中「人设 · 记忆关系图」、彩色圆节点（人设橙/我蓝/主题绿/记忆多色）带同色辉光、节点名白字写在圆内（长名圆内截断换行、点节点看全文详情）、关系边改弧线+箭头指向目标、边中点黑底白字关系标签沿弧线方向旋转、左侧竖排图例（人设/我/记忆/主题）。选中节点只亮相连边与标签、其余变淡；边很多（>70）时未选中只画弧线箭头不堆标签。搜索高亮、拖节点、导出 PNG 保留；导航栏与 WebView 底色同步深色。
- 未真编译（无 Xcode），单测未运行；JS 已抽出用 node --check 验语法。先小范围装机再推 1200 人，旧包保留回退。重点验：记忆网打开是深色关系图、圆内白字、弧线箭头与黑底关系标签、左侧图例、点记忆节点出详情、导出图片。

## fix40 (0.5.97 build110，基线 fix39)
- 辅助触控虚拟点击回 AmoreChat 评估：自动不可行，未假装实现。辅助触控是系统辅助功能，AmoreChat 无公开 API 能替用户点悬浮球/触发录制手势，也读不到当前前台应用；「创建新手势」的虚拟点击必须真人进菜单选、手动放位置，不会因打开其他 App 自动运行。
- 可行手动替代已集成（检测页新增「辅助触控一键回」区+可复制步骤+打开快捷指令按钮）：先建名为「回AmoreChat」的快捷指令（动作选 AmoreChat「回到 AmoreChat」），再到设置→辅助功能→触控→辅助触控，在「自定操作」单点/轻点两下/长按里选该快捷指令（列表底部快捷指令区）；之后在任何 App 点悬浮球即回 AmoreChat。也可放进自定顶层菜单格子（需点两下）。自动回来仍靠 fix39「锁定期回到 AmoreChat」自动化，人设锁手机文案已同步写清。
- 未真编译（无 Xcode），单测未运行；先小范围装机再推 1200 人，旧包保留回退。重点验：自定操作列表底部能选到「回AmoreChat」快捷指令、在微信点悬浮球回 AmoreChat、单点被占用时改轻点两下/长按。

## fix39 (0.5.96 build109，基线 fix38)
- 灵动岛识别非 AmoreChat 虚拟点击返回：评估不可行，未假装实现。灵动岛 Live Activity 由系统渲染，App 后台被挂起、读不到当前前台是哪个 App，iOS 无给第三方 App 合成触摸（虚拟点击灵动岛/浏览器里 AmoreChat）的公开 API，Widget 扩展不能后台轮询/点击；检查后台进程同样沙盒读不到。
- 可行替代已集成：新增快捷指令动作「锁定期回到 AmoreChat」（ForegroundContinuableIntent，openAppWhenRun=false）。用户建「App 已打开」自动化（立即运行、关运行时通知，步骤在检测页可复制）后，打开其他 App 时系统唤醒该动作，后台先判是否处于 AI 决定的锁定期（presented 且 unlockAt 未到，纯函数 AppLockReturnGate 有单测），是才请求系统带回 AmoreChat，没在锁不打断；应用名可选填、填了记一条回传。注意系统可能先弹确认才回前台（iOS 决定），不是无声虚拟点击，需真机验自动化立即运行时直接回还是要确认；要保证直接回可用已有动作「回到 AmoreChat」，但没在锁打开也会回、需手动开关自动化，检测页已写清。
- 灵动岛/锁屏手动点击直达：锁屏卡片与展开态加 widgetURL amorechat://open，紧凑/最小态点灵动岛系统默认打开本 App；这是真人点击入口，App 不能替点。
- 人设锁手机文案同步：写清灵动岛识别/虚拟点击做不到、锁定期自动返回走快捷指令自动化入口。
- 未真编译（无 Xcode），单测未运行；先小范围装机再推 1200 人，旧包保留回退。重点验：快捷指令能搜到「锁定期回到 AmoreChat」、建自动化后锁定期打开微信是否回 AmoreChat（或先弹确认）、没在锁打开微信不打断、点灵动岛回 AmoreChat。

## fix38 (0.5.95 build108，基线 fix37 编译通过源码)
- 申请看 TA 小手机 AI 真实回答：提示词明确告知 AI 在 AmoreChat 里确实有自己的小手机（日记/动态/仿微信/笔记），禁止否认小手机存在；按性格关系真心决定，第一行结论、第二行起第一人称理由，弹窗展示 AI 原话全文不用模板话术；判定容错（不同意/不答应算拒绝，结论不清不打开并展示原话）。
- 创建微信 JSON 容错同安卓：移植安卓 parseAiPhoneApps 容错——代码围栏/尾逗号/中文引号修复，{"apps":[...]}、顶层数组、单个 app 对象、{"data":{"apps":[...]}}、字段别名 title/label、content 字符串、items 对象数组、数字类型温度、type 缺失按名字推断（微信→wechat）都不再整批失败；此前 iOS 严格 Decodable 同一模型安卓能建苹果报 JSON 不行。新增 Fix38Tests。
- 聊天频率/生成间隔自定义时间：预设外加自定义 Stepper（生成间隔 5 分钟–7 天步进 5 分钟，聊天频率 1 分钟–7 天步进 1 分钟），存档字段不变、getter/setter 改 clamp 不再把自定义值打回默认；失败退避按间隔缩短不再固定 15 分钟压过小间隔。
- 流畅性（按 SwiftUI 文档 TimelineView paused/Equatable 思路）：主题粒子只在聊天 tab 跑、切其他 tab 停 20fps Canvas（四页保活隐藏页不跑）；小手机锁屏/桌面时钟只显示到分钟，TimelineView 由每秒改 everyMinute。
- AI 主动发信息：人设保存/启用/改频率后立即检查到期（此前等下一分钟循环像没生效）；会话自主失败不再静默，小条明确报错可重试；空回复/没落进会话退避重试不每分钟连环调模型；成功清旧错误。
- 切 tab 关闭其他窗口：selectTab 先关根 sheet（人设/世界书/设置/模型/历史搜索）并 dismiss 已呈现窗口栈、导航 pop 到根，再跳目标 tab，不让市场/人设窗口盖在新 tab 上。
- 未真编译（无 Xcode），先小范围装机再推 1200 人，旧包保留回退；重点验申请看 TA 小手机原话、让 AI 建微信、自定义 7 分钟频率、保存人设后主动消息、市场开详情点会话 tab。

## fix37 (0.5.94 build107，基线 fix36)
- 无私有权限组合推断打开了哪个 App：离开时拍信号快照（剪贴板 changeCount 只比计数不读内容、网络接口、电量），回来结算——快捷指令回传在离开窗口内直接实测确定 100%；否则组合推断：离开时长、剪贴板变化（偏社交/购物/浏览器）、其他音频在放/音频会话中断与次要音频静音提示（偏音乐/影音/通话）、网络切换（弱信号）、B 版通知探针横幅点没点，再结合历史实测打开次数/同时段习惯/配对停留时长排序给概率与理由，界面明标「推断（非实测）」，记录保留 50 条可清空。
- B 版通知探针集成（检测页开关，默认关）：离开 30 秒弹 Time-Sensitive 横幅「回来继续聊呀」，点横幅回 AmoreChat 并记录点击；回来时横幅还在判为在外面待住，结算后撤掉横幅不堆积。通知代理只转发探针点击，不抢其他通知。
- 诚实边界：推断不是实测，信号只能缩小类别、定不了唯一 App；剪贴板不读内容不弹隐私提示；未引入私有 API/entitlements。新增 AppInferenceTests（音频/剪贴板/历史先验/概率边界）。
- 未真编译（无 Xcode），先小范围装机再推 1200 人，旧包保留回退；重点验离开回来出推断、开探针切走 30 秒弹横幅点回、快捷指令回传时显示实测确定、复制内容回来推断理由含剪贴板。

## fix36 (0.5.93 build106，基线 fix35)
- 其他应用检测再想办法，能做的都做：新增快捷指令「记录关闭了应用」（App 已关闭自动化回传，与打开配对算停留时长，重复关闭不重复配对）+「记录手机事件」（专注模式开/关、连上 Wi-Fi/蓝牙、充电、睡眠等建对应自动化回传事件名）；检测页新增今日统计（每应用打开次数+已配对停留总时长）；打开回传同步更新灵动岛/锁屏 Live Activity 显示刚打开了什么（只更新已有活动、不新建不发声，通知模式关着不更新）；URL 回传补 amorechat://app-closed?name=微信。
- 走不通写清（页内）：私有 API 读前台要 springboard 私有权限、全能签导不进 entitlements 没权限沙盒拦截，未集成防包不干净；VPN/代理/DNS 要 NetworkExtension 权限且只见域名定不了应用；本地网络/蓝牙扫描只见设备；桌面小组件无 App Group 读不到主 App 数据改用 Live Activity。
- 未真编译（无 Xcode），先小范围装机再推 1200 人，旧包保留回退；重点验关闭自动化配对停留、今日统计、专注事件回传、打开微信灵动岛显示。

## fix35 (0.5.92 build105，基线 fix34)
- 其他应用打开检测想办法：新增快捷指令后台回传——AppIntent「记录打开了应用」（openAppWhenRun=false，自动化触发时后台记录、不打开 AmoreChat），检测页给出建自动化步骤（自动化→App→已打开勾一个应用→立即运行关通知→搜 AmoreChat 选该动作填应用名；一个应用一条，勾多个系统不说是哪个）+「打开快捷指令」「复制步骤」按钮。记录持久化（上限200条），检测页「最近打开记录」显示应用名/时间/来源可清空。
- 备选 URL 回传：注册 amorechat:// scheme，amorechat://app-opened?name=微信 可回传（会拉起本 App，不如后台记录）；离开记录：进后台记时刻、回前台结算，离开≥5秒记一条时长（只知离开多久、不知去向，杀进程也算）。
- 做不到写清（页内+代码注释）：屏幕使用时间/DeviceActivity 需苹果单独批准 FamilyControls 权限（全能签没有）且数据脱敏拿不到应用名单，未集成半成品；读其他应用通知不允许；剪贴板其他应用不会写、强读弹隐私提示；后台进程/在线沙盒读不到。已安装检测（canOpenURL）保留。
- 未真编译（无 Xcode），先小范围装机再推 1200 人，旧包保留回退；重点验快捷指令里能搜到「记录打开了应用」、建自动化后打开微信回 AmoreChat 检测页有记录且打开微信时不被拉回、离开回来有离开记录。

## fix34 (0.5.91 build104)
- 新增「检测其他应用」（人设→锁手机区入口）：iOS 沙盒读不到其他 App 的后台进程、是否在运行/在线、当前前台 App，公开 API 无此能力，界面已写清。能测的上限是已声明 URL Scheme（Info.plist/project.yml LSApplicationQueriesSchemes 23 个常用 App）的 canOpenURL 安装检测，显示已安装/未检测到+上次检测时间可刷新；已安装不代表后台运行或在线，未检测到也不能断定没装。想感知打开了哪个 App 只能靠快捷指令自动化。未引入私有 API。
- 未真编译（无 Xcode），先小范围装机再推 1200 人，旧包保留回退；重点验检测页已装 App 显示已安装、未装显示未检测到。

## fix33 (0.5.90 build103)
- 功能关联高中低一起修：TA小手机同意绑人设（切人设立即锁、申请中切人不算）；记忆绑人设开关与会话归属（账本按人设分存、旧会话不注入、关记忆/没选人设不带记忆网与账本、记忆图只看该人设）；生成快照人设（中途换人设语音/音色/锁/图片按原人设，中途关语音/关锁授权仍拦）；模型互斥门（主聊天与自主/查手机/假微信/结构化排队不并发双调，账号切换作废在途结构化/TTS/生图）；线路已出字不换线重试，TTS/生图只在接口不存在时试备用路径且不自动重试防重复计费，只读GET可换线；人设保存合并日记动态、市场同名导入保留本机设置、引擎开关取消不生效。
- 语音频率真生效，自主/查手机/仿微信回复走语音，续写按当前设置重定形态；锁卡与查手机不互挡、出卡关sheet、锁状态持久化杀App不绕过；主题全局应用清当前人设覆盖、预览可见、编辑目标不切人设、Frozen键带人设；自主只选中人设运行文案写清、手动重试只跑一类、会话自主失败15分钟重试、自主消息落自己会话；主动图片落原会话且只在开启时计数、TTS只在原会话未锁时自动播；仿微信按人设ID存（旧名迁移）、朋友圈按发起人设写；结构化请求不带世界书、锁卡文案不带记忆；网页来源语音等待/失败也显示。新增 FeatureLinkageTests。
- 未真编译（无 Xcode），先小范围装机再推 1200 人，旧包保留回退。

## fix32 (0.5.89 build102)
- 修复人设关闭语音输出仍输出：根因是回复形态只看全局「AI 每条回复回语音条」（默认开），人设「主动语音」开关从未被语音路径检查。现在全局与当前人设主动语音都开才回语音条；人设关了只回文字、不合成语音条、不自动本地朗读，生成中途关掉也拦下本条改回文本。未选人设时仍只看全局开关；手动点朗读/重新生成语音是用户主动操作，不受影响。人设页说明已写清。
- 未真编译（无 Xcode），先小范围装机再推 1200 人，旧包保留回退；重点验人设关主动语音后发消息只回文字、人设开+全局开回语音条。

## fix31 (0.5.88 build101)
- 锁手机干净修复：删 AppReturnService/AppReturnNotifyService 两服务 + docs/app-return-signing 签名 docs + 全部死调用（syncAppReturn/allowExit/通知弹回分支/白名单访问器），私有 API 弹回代码不再进包。确认 iOS 只能锁 AmoreChat 内、其他 App 锁不了：打开其他 App 不弹回不拦截不通知，倒计时内回 AmoreChat 仍显示锁卡。
- 防误触：只有独立一行 [[锁手机]]（代码块内不算）才触发，「不会锁你手机」等自然语言不再误锁。标记从聊天正文（流式含未写完前缀）、落盘、通知、语音、结构化/自主/小手机回复中剥离，不回灌模型。
- 锁权利提示词只注入主聊天，自主/小手机/锁卡文案生成不再带，避免标记漏进日记/假微信。
- 关授权/换人设/删人设立即解锁收卡（在途文案生成作废）；文案生成等主聊天生成结束再调、原话截断 500 字。
- 未真编译（无 Xcode），先小范围装机再推 1200 人，旧包保留回退；重点验开开关不锁、AI 独立行标记才出卡且正文无标记、说不会锁不误触、关授权立即解锁、切其他 App 不弹回。

## fix30 (0.5.87 build100)
- 锁手机改给 AI 权利：人设开关打开只是授权，不立即锁、不启动弹回/通知；AI 按人设自己决定锁（回复写 [[锁手机]] 或明确说锁）才在 AmoreChat 内出锁卡 10 分钟。界面写清苹果只能锁 AmoreChat 内、其他 App 锁不了，打开其他 App 不弹回不拦截；白名单/快捷指令锁其他 App 入口移除，旧数据字段保留兼容。
- 未真编译（无 Xcode），先小范围装机再推 1200 人，旧包保留回退；重点验开开关不锁、AI 决定锁才出卡、切其他 App 不弹回。

## fix29 (0.5.86 build99)
- 打开其他 App 被弹回 AmoreChat 时显示惩罚卡片（截图同款：深色底+白色圆角卡、头像/名字橙色、标题+正文、倒计时、「回到桌面」按钮）。标题与正文真调当前模型按人设生成（生成中显示加载，失败可重试，不编造文案）；倒计时 10 分钟到点自动解开收卡，倒计时内再打开其他 App 弹回仍显示同一卡同一文案。触发三路：私有 API 弹回、点 B 方案通知横幅、快捷指令自动化拉回；人设锁关着不出卡。「回到桌面」收卡退回主屏幕，锁本身不关。头像取主题 AI 头像，无则名字首字。
- 未真编译（无 Xcode），先小范围装机再推 1200 人，旧包保留回退；重点验开锁后切其他 App 弹回出卡、文案是 AI 生成、倒计时与回到桌面。

## fix28 (0.5.85 build98)
- 小手机仿微信改真仿深色微信（按截图）：微信/通讯录/发现/我四 tab，黑底列表、搜索框、绿色选中底栏、绿气泡对话页、微信式时间（昨天/星期X/下午3:28），外层导航栏在微信页隐藏、左上返回小手机桌面。
- 不内置任何内容：聊天列表初始空（暂无聊天），通讯录只有当前真人设（星标朋友），朋友圈初始空（暂无动态）；新的朋友/群聊/视频号/服务等只是微信结构入口，点开暂无内容，不塞假联系人假消息假动态。
- AI 真写填充：通讯录点人设真调模型回复进聊天列表；发现/我-朋友圈点相机让当前模型按人设真写一条动态落盘；自主模式写的微信消息/动态照常出现在这里。
- 未真编译（无 Xcode），先小范围装机再推 1200 人，旧包保留回退。

## fix27 (0.5.84 build97)
- 查看小手机改视频同款：弹窗「X 想看你的手机」，「不给」逐次缩小且文案变化（……你确定要拒绝我吗？等），点「给他」后全屏「X 拿走了你的手机，他在看的时候你点不了屏幕」，随后顶部「X 正在操作你的手机」自动翻聊天列表并打开其他对话记录滚动高亮（用户不可操作）；同时真调模型看小手机摘要+其他对话，回应以黑条横幅显示并落回当前会话，模型输出 [[删除对话:标题]] 时真删该其他对话（当前会话不删）并在会话留系统小条「X 删除了你和 Y 的对话」。

## fix26 (0.5.83 build96)
- 集成 B 方案免权限通知弹回（AppReturnNotifyService）：人设锁其他 App 开启后，切到其他 App 约 1 秒弹 Time-Sensitive 本地通知，点横幅回 AmoreChat，全能签默认签名可用、无需导入 entitlements（勾「时间敏感通知」可穿透专注模式）。与人设开关同步（唯一来源），不抢 AmoreNotifications 通知代理，临时放行（快捷指令/支付页）共用窗口，回 App 清除待弹/已弹横幅。白名单为空始终兜底；有白名单且私有 API 弹回可用时自动关防误报，私有权限未生效时启用兜底（打开白名单 App 也会弹，界面已写清）。旧离开即时通知移除，避免双通知。

## fix25 (0.5.82 build95)
- 人设锁手机白名单：勾选能打开的 App（常用 App 预设+自定义 Bundle ID），其余打开弹回；一个不勾=全锁。白名单需私有 API 权限生效，快捷指令兜底不自动同步；勾白名单后关离开通知兜底防误报。新包新增通知方案已核对（现有离开通知同理），未重复集成。

# AmoreChat iOS fix6 修复记录

本次修改：
1. 自主模式的最近生成时间、轮换序号、摘要和重试时间改为按 Persona UUID 分开保存，避免不同人设共享状态。首次升级时会把旧版全局状态迁移到当时选中的人设，保留已有进度。
2. 前台自主生成请求返回后再次确认人设仍存在且自主模式仍开启；若请求已取消，不再写入内容，也不把取消记成生成失败。
3. 小手机首次安装数据改为空白，不再自动生成演示任务、钱包流水、收藏、分身、记忆墙和营养记录。已有本地 JSON 数据仍会正常读取，不主动清除。

验证：对本次修改涉及的 Swift 文件执行 `swiftc -parse`，语法解析通过。未进行 Xcode/iOS SDK 完整构建或真机测试。

## fix8 (0.5.65 build78) 未真编译
- 语音条：按住说话录音发送，气泡喇叭波形+秒数点播放/暂停，转文字按钮/长按，系统Speech转文字显示气泡下方，失败中文提示；AI在用户发语音或主动语音触发时用已配TTS音色回语音条并自动播放一次。
- 打开TA的小手机先弹窗申请，真调模型按人设性格/关系判断同意/拒绝，拒绝不给看；AI查我的小手机弹窗保留。
- 灵动岛/通知模式默认开启，首次启动请求授权启动Live Activity，用户手动关过尊重关闭。

## fix10 (0.5.67 build80) 自主模式修复 + 后台刷新
- 原因：后台自主只跑自有API、服务器模型直接跳过；前台冷启动鉴权未就绪首次检查报错退避15分钟；模型不输出严格JSON整轮失败。
- 修：后台服务器模型从Keychain恢复登录态+续期真调；前台未就绪静默等循环；纯文本回复兜底落盘。
- 后台：UIBackgroundModes fetch+processing，BGAppRefreshTask+BGProcessingTask双注册双调度（需网络），设置页引导开系统后台App刷新。iOS后台时机系统决定、不保证准时/每次，强退不唤醒，错过打开补跑最多3轮。
- 未真编译（无Xcode），先小范围装机再推1200人，旧包保留回退。

## fix12 (0.5.69 build82) 小人互动短句多样
- 提示条缩短（戳了小人 ×3 等随机），气泡两三个字随机。
- 模型触发词带随机角度（撒娇/吐槽/吃醋/反撩等）+时段+累计戳次，限20字内、maxTokens 80，并避开最近短回复防重复。
- 本地兜底按人设性格关键词分池（霸总/高冷/温柔/阳光/傲娇/病娇/国风/调皮）+时段+累计戳次，避开上一句。
- 未真编译（无Xcode），先小范围装机再推1200人，旧包保留回退。

## fix14 (0.5.71 build84, 基线=编译通过fix12)
- 移植fix13: 播完波纹停; 文本/语音形态定死不突然转。
- 内部线路切换: 当前域名网络失败/网关拦截/5xx时自动切候选域名重试并记住新线路(只读+登录/续期,聊天未出字前最多换2次)。
- 账号防掉: 后端/网络异常不清登录态; 续期失败清pending自动重试; 快照对不上不登出; 单次401先续期; Keychain改AfterFirstUnlock。

## fix15 (0.5.72 build85, 基线=编译通过fix14)
- 语音回复去掉「语音生成中/正在说话」占位气泡：等TTS生成好再一次性发出语音条，期间只显示思考行/输入中点点；网页来源胶囊等语音条发出后再显示。
- TTS合成失败自动重试共3次；仍失败不自动翻成文本，显示「语音没发出来，重新生成」入口。转文字仍只长按触发，默认不显示。
- 网页来源胶囊缩小：图标23→18、字号14→12、内边距减小。
- 未真编译（无Xcode），先小范围装机再推1200人，旧包保留回退。

## fix16 (0.5.73 build86, 基线=fix15)
- 去掉聊天思考行显示（思考中/思考过程）；等待期间只显示输入中点点。
- 未真编译（无Xcode），先小范围装机再推1200人，旧包保留回退。

## fix17 (0.5.74 build87, 基线=fix16)
- 凭据/快照不绑域名: 换线路后不因当前域名不同当未登录, 只校验合法https origin。
- refresh不重放: 换线重试不再重发refresh; 结果未确认(网络/5xx)保留pending不重放旧refreshToken防判死, access有效继续用, 过期才提示重登; 网关拦截/限流/4xx确定未消费才清pending。
- 语音卡点恢复: 重启后未生成好的语音回复标记失败给入口; 重新生成只重合成该条语音(按消息id挂载/标记, 换会话不串条, 防重复点)。
- 思考开关残留去掉: 设置页思考自动折叠开关、主题思考过程字段、死思考视图/标题删除(深度思考能力本身不动)。
- 未真编译（无Xcode），先小范围装机再推1200人，旧包保留回退。

## fix18 (0.5.75 build88, 基线 fix17)
- 思考过程恢复显示，自定义主题「显示选项」可开关，默认关。
- 显示选项新增「网页来源」开关（默认开，关后不显示网页胶囊）。
- 语音气泡加入主题自定义：用户/AI 气泡颜色、文字颜色、圆角（聊天页「语音气泡」区），未设置保持原样。
- 未真编译（无 Xcode，只做 diff/括号核对），先小范围装机再推 1200 人，旧包保留回退。

## fix19 (0.5.76 build89, 基线 fix18)
- 显示选项关掉后布局收缩不留空位：名称（角色/用户名称）关掉时标题不进消息 VStack；统计类（模型名称/提供商/Token/时间戳/消息时间/状态标签）全关时统计行不进 VStack，行内统计全关时不再渲染空 HStack；可见正文为空时正文块不占位。思考/网页来源本就是条件渲染，关掉直接收缩。
- 未真编译（无 Xcode，只做 diff/括号核对），先小范围装机再推 1200 人，旧包保留回退。

## fix20 (0.5.77 build90, 基线 fix19)
- 会话自主聊天：人设「自主模式」区新增开关+频率（15/30分钟、1/3/6小时），到点真调当前模型在当前会话主动发一条，错过不补刷、生成中不打断、失败等下个频率。
- 锁其他 App：人设新增开关。iOS 不能强制从其他 App 拉回、也看不到打开哪个 App，不假装：离开 AmoreChat 立刻发通知，点通知回来；真锁引导用系统「引导式访问」（连按三下侧边键），附打开系统设置按钮。
- 未真编译（无 Xcode，只做 diff/括号核对），先小范围装机再推 1200 人，旧包保留回退。

## fix21 (0.5.78 build91, 基线=fix20)
- 锁其他App改走快捷指令: 人设「锁其他App」开启后显示建自动化步骤(自动化→App→已打开勾其他App→立即运行→动作「回到AmoreChat」), 「打开快捷指令」按钮跳转shortcuts://, 「复制步骤」一键复制; 新增AppIntent「回到AmoreChat」(openAppWhenRun)供自动化选用。自动化只能用户手动建, App不能代建; 离开通知保留。
- 未真编译(无Xcode), 先小范围装机再推1200人, 旧包保留回退。

## fix22 (0.5.79 build92, 基线=fix21)
- AI查用户小手机核通: 回复提出查/看/翻小手机即弹窗同意/拒绝, 同意才给摘要(日记/待办/任务/收藏/钱包条数标题, 不含专属空间原文), 拒绝什么都不给; 扩触发词(查我小手机/手机给我看等); 看完的回应直接发进当前会话, 不只弹提示。
- 未真编译(无Xcode), 先小范围装机再推1200人, 旧包保留回退。

## fix23 (0.5.80 build93, 基线=fix22)
- 记忆网: 关键记忆条+近期高频主题织成节点/关系图(人设/我/记忆/主题), 人设「记忆」页打开HTML力导向图(WebView, 拖动/搜索/点节点详情/导出PNG), 可分享HTML文件发出去; 聊天时相关子图随内置提示词发送, 模型按图回忆不编造。
- 记忆优化: 关键账本上限20→40(注入仍只带最新24条控token), 提取关键词扩(喜好/名字/计划/秘密/家人等)、句长放宽; 长期记忆召回整词+中文二元组匹配。
- 抵达文本上限自动压缩: 请求历史>=容量85%时先等摘要压缩完成再发本轮(失败照常发原文不堵聊天, 同一轮不重复计费); 未到上限仍后台摘要。引擎截断最近12条时保留压缩摘要首条, 不再白压。
- 未真编译(无Xcode), 先小范围装机再推1200人, 旧包保留回退。

## fix24 (0.5.81 build94, 基线=fix23)
- 锁其他App集成用户提供的全能签弹回包: 新增AmoreChat/Core/AppReturnService.swift(SpringBoardServices私有API轮询前台App, 非自己即SBSLaunch拉回, 静音音频+BackgroundTask保活, 回主屏幕/息屏不弹, 强杀失效); Info.plist/project.yml后台模式加audio(保留fetch/processing); 签名文件docs/app-return-signing/app-return-entitlements.plist+README(全能签导入三个launchapplications键, 普通签名/上架不生效)。
- 开关仍在人设: 启用人设appLockEnabled为唯一来源, 启动/回前台/进后台/关人设页/保存启用删除人设时同步服务, 关开关保存即停; 人设页显示运行/权限可能未生效状态, 快捷指令自动化保留兜底(打开快捷指令临时放行5分钟, 支付页放行3分钟)。
- 包内小修: SBSCopy字符串引用计数修正防轮询泄漏; 关锁不deactivate音频session防打断语音播放; 启动探活读不到前台App提示重签。
- 未真编译(无Xcode), 先小范围装机再推1200人, 旧包保留回退; 重点验全能签注入权限后切微信约1秒弹回、人设关开关后不弹。
