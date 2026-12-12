# iOS 主题中心覆盖清单

状态：新增用例待 macOS CI 编译及 iOS Simulator 执行。本次只做静态 Swift grammar parse、git diff --check 与视频字节一致性检查；没有运行本机 Swift 或启动 CI。不得将下表解释为“每项已通过”。验收范围是现有 App 五页设置，上游固定 a3613c8；不包括没有入口的 PIP、群组、Token speed。

UI=ThemeCenterCoverageUITests，R=ThemeRendererCoverageTests。所有 UI 启动带 --isolated-ui-test 与 --theme-coverage-ui-test；视频用例额外 --theme-coverage-video。真实编辑器、保存器、importer、cropper 和 renderer 均保留。表中“操作”只证明控件与状态，不自动证明视觉正确；截图是 CI 人工复核证据。

| 设置 key / 入口 | UI 用例与断言 | Renderer 断言 / 限制 |
|---|---|---|
| use_system_theme、theme_mode | BasicModesColorsAndAllGlobalFontChoices：跟随、浅/深选择、保存重开 | R.BasicColorHEXRGBHSVProjectToSameActualPixels：appearance system/light/dark 投影；系统实际切主题需人工 |
| use_custom_colors、custom_primary_color、custom_secondary_color、on_color_mode | Basic：开关、HEX 含 alpha、自动回退、auto/light/dark | R.BasicColor…：HEX/RGB/HSV 构造同色，经 production setter/resolver 后实际像素一致；原生 ColorPicker RGB/HSV 面板手动操作未自动化 |
| use_custom_font、font_type、system_font_name、custom_font_path、font_scale | Basic：5 系统字体、file 来源、owned 文件名、倍率滑杆 | R.FontSourcesAllScopesRegisterOwnedFileAndChangeRenderedText：系统字体文件可读、ownedURL、CoreText 注册、>=3 种文字像素、倍率像素改变；未走系统文件 picker |
| use_background_image、background_media_type、background_image_uri | ImageBackgroundSavedResourceRecropBlurOpacityAndRemove、VideoFixtureTypeMuteLoopOpacityOwnedResourceAndRemove：启用、image/video、保存、移除 | R.BackgroundImageOpacityBlurAndAvatarShapeChangePixels、OwnedVideoReallyDecodesFrameAndPersistsReference：资源解码、owned 引用持久化；原生照片/文件 picker 未覆盖 |
| background_image_opacity、use_background_blur、background_blur_radius | ImageBackground：开关、滑杆；Video：透明度滑杆 | R.Background…：原图/不透明/模糊像素不相同 |
| 背景重新裁剪、四边界 | ImageBackground：真实已保存图片→cropper→调左/上→应用，新文件名变化 | 保存成功校验引用；裁剪构图正确性截图复核，右/下边界未单独自动调节 |
| video_background_muted、video_background_loop | Video：双向开关、image/video 切换、保存移除 | R.OwnedVideo…：AVFoundation track、duration、96x64 帧解码；实际静音、循环、后台/减少动态暂停需人工 |
| chat_style、cursor_user_bubble_follow_theme、cursor_user_bubble_color、cursor_user_bubble_liquid_glass、cursor_user_bubble_water_glass | BothBubbleSourcesGlassModesAllNineSliceSlidersFontsAndAvatarShape：Cursor 分支、颜色、互斥 | R.InputAndInterfaceRendererProjectionsAndGlassExclusion：玻璃互斥；Cursor 真屏外观需截图/人工 |
| bubble_show_avatar、bubble_wide_layout_enabled、bubble_image_render_mode | BothBubble…：头像/宽布局双向、nine_patch/tiled_nine_slice | R.Background…：头像可见性投影；R.BubbleStyleColorsCornersWidthPaddingAndReasoningVisibilityProject：宽度；R.NinePatchImportAndEveryCropRepeatScaleChangesActualDrawing：两模式实际绘图差异 |
| bubble_rounded_corners_enabled、bubble_ai_rounded_corners_enabled | BothBubble：双方圆角双向 | R.BubbleStyle…：radius 18/0 |
| bubble_user_bubble_color、bubble_user_text_color、bubble_ai_bubble_color、bubble_ai_text_color | BothBubble：四个 HEX 控件确认 | R.BubbleStyle…：双方 bg/fg 投影 |
| bubble_user_bubble_liquid_glass、bubble_user_bubble_water_glass、bubble_ai_bubble_liquid_glass、bubble_ai_bubble_water_glass | BothBubble：双方双向玻璃/图片互斥 | R.InputAndInterface…：玻璃互斥；玻璃折射/材质实际外观需人工 |
| bubble_user_use_image、bubble_ai_use_image、bubble_user_image_uri、bubble_ai_image_uri | BothBubble：启用、owned 源图名、source guide、移除 | R.NinePatch…：真实 .9.png marker 解析 0.25/0.75、剥边后32x32、非空绘图 |
| bubble_user_image_crop_left/top/right/bottom、bubble_ai_image_crop_left/top/right/bottom | BothBubble：展开后逐一调8滑杆（/表示每个完整key） | R.NinePatch…：每边分别改变，实际像素必须变化 |
| bubble_user_image_repeat_start/end/repeat_y_start/repeat_y_end/scale、bubble_ai_image_repeat_start/end/repeat_y_start/repeat_y_end/scale | BothBubble：逐一调10滑杆 | R.NinePatch…：每个值独立改变，实际像素必须变化 |
| bubble_content_padding_left/right、bubble_ai_content_padding_left/right | BothBubble：逐一调4滑杆 | R.BubbleStyle…：左边距投影25；右边距视觉未独立断言 |
| bubble_user_use_custom_font/font_type/system_font_name/custom_font_path、bubble_ai_use_custom_font/font_type/system_font_name/custom_font_path | BothBubble：双方启用、5系统字体、file、owned名、移除（/后补相同bubble_user_/bubble_ai_前缀） | R.FontSources…：双方实际字体注册、文字像素、倍率 |
| custom_user_avatar_uri、custom_ai_avatar_uri、avatar_shape、avatar_corner_radius | BothBubble：两个头像移除、圆/方、圆角；Draft…：DEBUG入口→真实头像cropper→位置/缩放→owned-square-decoded | R.Background…：双方圆/方/圆角像素；DEBUG入口不代表系统照片选择通过 |
| custom_chat_title | ChatDisplayFlagsReallyHideAndRestoreReasoningBody：编辑并保存 | 真屏标题视觉需截图复核 |
| show_thinking_process | ChatDisplay…：真实含reasoning且thinkingRequested=true消息，展开有正文；保存false后按钮与正文均消失；true后再次展开 | R.BubbleStyle…：MessageThinkingPresentation显示/隐藏；依赖主会话MessageThinkingView实现，不能仅看toggle值 |
| show_model_provider、show_model_name、show_role_name、show_user_name、show_message_token_stats、show_message_timing_stats、show_message_timestamp、show_status_tags | ChatDisplay：逐个开/关并保存 | 只断言控件操作；模型metadata缺真实active配置，显示内容/各文本像素未单独断言，需人工 |
| show_input_processing_status、show_chat_floating_dots_animation | ChatDisplay：双向开关并保存 | 未制造真实压缩/等待瞬态，动态呈现未覆盖，需人工 |
| input_style、chat_input_floating、chat_input_transparent、chat_input_liquid_glass、chat_input_water_glass | EveryInputLayoutFloatingTransparencyAndExclusiveGlass：original/classic/agent逐种保存，浮动/透明双向、玻璃互斥 | R.InputAndInterface…：布局投影、圆角28/8、inset14/0、透明bg、玻璃互斥；真屏Composer几何由另一任务覆盖 |
| status_bar_hidden、status_bar_transparent、use_custom_status_bar_color、custom_status_bar_color | InterfaceStatusToolbarHeaderDrawerEverySwitchChoiceAndColor：条件显示分支、开关/颜色保存 | 状态栏实际遮盖/颜色需截图和真机人工 |
| toolbar_transparent、use_custom_app_bar_color、custom_app_bar_color、chat_header_transparent、chat_header_overlay_mode | Interface：条件分支、双向开关、HEX保存、真屏截图 | R.InputAndInterface…：toolbar/header透明与自定义nav.bg投影；overlay避让视觉未独立断言 |
| force_app_bar_content_color_enabled、app_bar_content_color_mode、chat_header_history_icon_color | Interface：双向启用、light/dark选择、HEX | R.InputAndInterface…：nav.fg黑/白；历史图标实际颜色需截图复核 |
| navigation_drawer_water_glass、navigation_drawer_button_liquid_glass、use_custom_navigation_drawer_background_color、custom_navigation_drawer_background_color、use_custom_navigation_drawer_accent_color、custom_navigation_drawer_accent_color | Interface：逐项双向/HEX保存，打开真侧栏截图 | R.InputAndInterface…：drawer.bg投影；水玻璃/强调色各像素未断言 |
| 保存草稿、保存并应用、关闭取消/放弃/保存继续、重置草稿、切默认/人设目标 | DraftCancelDiscardSaveContinueResetTargetsAndFixtureAvatarCrop：磁盘草稿重开、保存重开、reset提示、persona切回默认隔离 | 原有 OperitThemeTests、ThemeLocalStoreTests 覆盖baseline、reset保留字段、owned安全；本新增UI目标Picker用唯一中文label，编辑器文件不在本任务修改范围 |

限制：ColorPicker原生RGB/HSV编辑面板、最近颜色点击、非法HEX/短HEX、cropper取消、系统PhotoPicker/DocumentPicker授权/取消/导入、恶意资源与账户切换竞态、JSON高级编辑/云目录/开源许可菜单未新增自动化。菜单云主题需网络，隔离fixture不访问网络，不使用真实照片/账号。

集成：AppControllerFactory在两个旗标同时存在时 seed(root:) 并使用配置好的本机backend；App bind后 await applyTheme() 并return，跳过网络；root DEBUG overlay挂 ThemeCoverageUITestControls。由主会话集成，未在此提交修改App/Factory/Composer/Transcript/版本/workflow。系统字体从CoreText实际URL读取；视频为Android合成fixture逐字节内嵌，仅DEBUG编译。
