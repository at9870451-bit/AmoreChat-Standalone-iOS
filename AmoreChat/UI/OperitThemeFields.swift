// Native translation of Operit theme sections; LGPL-3.0-only.
// a3613c86176c555dce34e0274c997e3ffdc4ad3e; modified 2026-12-12.
import SwiftUI

@MainActor struct OperitThemeFields: View {
    let tab: OperitThemeEditor.Tab
    @Binding var values: OperitThemeValues
    let onResource: (String, Bool) -> Void
    var body: some View {
        VStack(spacing: 16) {
            switch tab {
            case .basic: basic
            case .background: background
            case .chat: OperitChatFields(values: $values, onResource: onResource)
            case .input: input
            case .interface: interface
            }
        }
    }
    private var basic: some View {
        VStack(spacing: 16) {
            OperitSection("外观") {
                toggle("跟随系统", "use_system_theme")
                if !values.bool("use_system_theme") { choice("主题模式", "theme_mode", [("light", "浅色"), ("dark", "深色")]) }
                Text("iOS 使用系统语义色作为动态基底；系统未开放壁纸取色接口。自定义主色、辅色可覆盖基底。").font(.footnote).foregroundStyle(.secondary)
            }
            OperitSection("自定义配色") {
                toggle("自定义颜色", "use_custom_colors")
                if values.bool("use_custom_colors") {
                    OperitColorField(title: "主色", key: "custom_primary_color", values: $values)
                    OperitColorField(title: "辅色", key: "custom_secondary_color", values: $values)
                    choice("前景文字", "on_color_mode", [("auto", "自动"), ("light", "浅色"), ("dark", "深色")])
                }
            }
            OperitFontFields(values: $values, prefix: "", title: "全局字体", onResource: onResource)
            OperitSection("字号") { slider("字号倍率", "font_scale", 0.8...1.5, step: 0.1) }
        }
    }
    private var background: some View {
        OperitSection("应用背景") {
            toggle("启用自定义背景", "use_background_image")
            if values.bool("use_background_image") {
                choice("媒体类型", "background_media_type", [("image", "图片"), ("video", "视频")])
                OperitResourceField(title: values.string("background_media_type") == "video" ? "视频（≤30 MiB）" : "背景图片", key: "background_image_uri", values: $values, photos: values.string("background_media_type") != "video", onResource: onResource)
                if values.string("background_media_type") == "video" {
                    toggle("静音", "video_background_muted"); toggle("循环播放", "video_background_loop")
                    Text("应用进入后台或开启减少动态效果后暂停视频。视频不应用图片模糊。").font(.footnote).foregroundStyle(.secondary)
                } else {
                    Button("重新裁剪已选图片") { onResource("crop:background_image_uri", false) }
                        .accessibilityIdentifier("operit.resource.crop.background_image_uri")
                    toggle("背景模糊", "use_background_blur")
                    if values.bool("use_background_blur") { slider("模糊半径", "background_blur_radius", 1...30, step: 1) }
                }
                slider("透明度", "background_image_opacity", 0.1...1, step: 0.05)
            }
        }
    }
    private var input: some View {
        OperitSection("输入栏") {
            Picker("交互布局", selection: Binding(get: { values.explicitInputStyle ?? "original" }, set: { values.strings["input_style"] = $0 })) {
                Text("原版布局").tag("original").accessibilityIdentifier("operit.option.input_style.original")
                Text("经典").tag("classic").accessibilityIdentifier("operit.option.input_style.classic")
                Text("智能体").tag("agent").accessibilityIdentifier("operit.option.input_style.agent")
            }.accessibilityIdentifier("operit.input_style")
            toggle("透明输入栏", "chat_input_transparent")
            Toggle("浮动输入栏", isOn: Binding(get: { values.explicitInputFloating ?? true }, set: { values.setToggle("chat_input_floating", $0) }))
                .accessibilityIdentifier("operit.chat_input_floating")
            if values.explicitInputTransparent {
                toggle("液态玻璃（原生材质适配）", "chat_input_liquid_glass")
                toggle("水玻璃（原生材质适配）", "chat_input_water_glass")
            }
            Text("两种玻璃使用 iOS 原生材质和边缘高光；未复制 Android 专用折射引擎。").font(.footnote).foregroundStyle(.secondary)
        }
    }
    private var interface: some View {
        VStack(spacing: 16) {
            OperitSection("状态栏") {
                toggle("隐藏状态栏", "status_bar_hidden")
                if !values.bool("status_bar_hidden") {
                    toggle("透明状态栏", "status_bar_transparent")
                    if !values.bool("status_bar_transparent") {
                        toggle("自定义状态栏颜色", "use_custom_status_bar_color")
                        if values.bool("use_custom_status_bar_color") { color("状态栏颜色", "custom_status_bar_color") }
                    }
                }
            }
            OperitSection("工具栏与头部") {
                toggle("工具栏透明", "toolbar_transparent")
                if !values.bool("toolbar_transparent") {
                    toggle("自定义工具栏颜色", "use_custom_app_bar_color")
                    if values.bool("use_custom_app_bar_color") { color("工具栏颜色", "custom_app_bar_color") }
                }
                toggle("聊天头部透明", "chat_header_transparent")
                if values.bool("chat_header_transparent") { toggle("头部覆盖聊天内容", "chat_header_overlay_mode") }
                toggle("强制顶部文字与图标颜色", "force_app_bar_content_color_enabled")
                if values.bool("force_app_bar_content_color_enabled") { choice("顶部内容", "app_bar_content_color_mode", [("light", "浅色"), ("dark", "深色")]) }
                color("历史按钮颜色", "chat_header_history_icon_color")
                Text("本应用没有画中画聊天窗口，故不展示其图标颜色选项。").font(.footnote).foregroundStyle(.secondary)
            }
            OperitSection("侧栏") {
                toggle("侧栏水玻璃", "navigation_drawer_water_glass")
                toggle("侧栏按钮液态玻璃", "navigation_drawer_button_liquid_glass")
                toggle("自定义侧栏背景", "use_custom_navigation_drawer_background_color")
                if values.bool("use_custom_navigation_drawer_background_color") { color("背景颜色", "custom_navigation_drawer_background_color") }
                toggle("自定义侧栏强调色", "use_custom_navigation_drawer_accent_color")
                if values.bool("use_custom_navigation_drawer_accent_color") { color("强调颜色", "custom_navigation_drawer_accent_color") }
            }
        }
    }
    private func toggle(_ title: String, _ key: String) -> some View { OperitToggle(title: title, key: key, values: $values) }
    private func choice(_ title: String, _ key: String, _ options: [(String, String)]) -> some View { OperitChoice(title: title, key: key, options: options, values: $values) }
    private func color(_ title: String, _ key: String) -> some View { OperitColorField(title: title, key: key, values: $values) }
    private func slider(_ title: String, _ key: String, _ range: ClosedRange<Double>, step: Double) -> some View { OperitSlider(title: title, key: key, range: range, step: step, values: $values) }
}
