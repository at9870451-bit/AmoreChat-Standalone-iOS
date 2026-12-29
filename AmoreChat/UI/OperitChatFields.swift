// Adapted from Operit ThemeSettingsChatTab/CoreSections, LGPL-3.0-only.
// a3613c86176c555dce34e0274c997e3ffdc4ad3e; modified for AmoreChat 2026-12-12.
import SwiftUI

struct OperitChatFields: View {
    @Binding var values: OperitThemeValues
    let onResource: (String, Bool) -> Void
    private let display: [(String, String)] = [
        ("show_thinking_process", "思考过程"), ("show_web_sources", "网页来源"),
        ("show_model_provider", "模型提供商"),
        ("show_model_name", "模型名称"), ("show_role_name", "角色名称"), ("show_user_name", "用户名称"),
        ("show_message_token_stats", "消息 Token 估算"), ("show_message_timing_stats", "消息时间"),
        ("show_message_timestamp", "时间戳"), ("show_status_tags", "状态标签"),
        ("show_input_processing_status", "输入处理状态"), ("show_chat_floating_dots_animation", "等待动画")]
    var body: some View {
        VStack(spacing: 16) {
            OperitSection("聊天风格") {
                OperitChoice(title: "布局", key: "chat_style", options: [("cursor", "Cursor"), ("bubble", "气泡")], values: $values)
                if values.string("chat_style") == "cursor" {
                    toggle("用户气泡跟随主题", "cursor_user_bubble_follow_theme")
                    if !values.bool("cursor_user_bubble_follow_theme") { color("用户气泡颜色", "cursor_user_bubble_color") }
                    glass("cursor_user_bubble")
                } else {
                    toggle("显示头像", "bubble_show_avatar")
                    toggle("宽布局", "bubble_wide_layout_enabled")
                    OperitChoice(title: "图片气泡模式", key: "bubble_image_render_mode", options: [("nine_patch", "九切拉伸"), ("tiled_nine_slice", "平铺九宫格")], values: $values)
                }
            }
            if values.string("chat_style") == "bubble" {
                side("user", title: "用户气泡")
                side("ai", title: "AI 气泡")
            }
            OperitSection("头像与名称") {
                OperitResourceField(title: "局部用户头像", key: "custom_user_avatar_uri", values: $values, onResource: onResource)
                OperitResourceField(title: "AI 头像", key: "custom_ai_avatar_uri", values: $values, onResource: onResource)
                OperitChoice(title: "头像形状", key: "avatar_shape", options: [("circle", "圆形"), ("square", "方形")], values: $values)
                if values.string("avatar_shape") == "square" {
                    OperitSlider(title: "方形圆角", key: "avatar_corner_radius", range: 0...16, step: 1, values: $values)
                }
                TextField("自定义聊天标题", text: Binding(get: { values.string("custom_chat_title") }, set: { values.strings["custom_chat_title"] = $0 }))
                    .accessibilityIdentifier("operit.custom_chat_title")
                Text("全局用户名和头像仍可在侧栏个人资料中独立编辑；局部头像优先。人设选择与主题目标一致。").font(.footnote).foregroundStyle(.secondary)
            }
            OperitSection("语音气泡") {
                color("用户语音气泡颜色", "voice_user_bubble_color")
                color("用户语音文字颜色", "voice_user_text_color")
                color("AI 语音气泡颜色", "voice_ai_bubble_color")
                color("AI 语音文字颜色", "voice_ai_text_color")
                OperitSlider(title: "语音气泡圆角", key: "voice_bubble_corner_radius", range: 0...24, step: 1, values: $values)
            }
            OperitSection("显示选项") {
                ForEach(display, id: \.0) { row in OperitToggle(title: row.1, key: row.0, values: $values) }
                Text("Token 为文字估算，不是服务商账单用量。当前消息不存完整生成时长，因此不展示 Token 速度开关。").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
    private func side(_ side: String, title: String) -> some View {
        VStack(spacing: 16) {
            OperitSection(title) {
                glass("bubble_\(side)_bubble")
                toggle("圆角", side == "user" ? "bubble_rounded_corners_enabled" : "bubble_ai_rounded_corners_enabled")
                color("气泡颜色", "bubble_\(side)_bubble_color")
                color("文字颜色", "bubble_\(side)_text_color")
                toggle("使用图片气泡", "bubble_\(side)_use_image")
                if values.bool("bubble_\(side)_use_image") { image(side) }
            }
            OperitFontFields(values: $values, prefix: "bubble_\(side)_", title: title + "字体", onResource: onResource)
        }
    }
    private func image(_ side: String) -> some View {
        let prefix = "bubble_\(side)_image_"
        return VStack(alignment: .leading, spacing: 12) {
            OperitResourceField(title: "图片（支持 .9.png）", key: prefix + "uri", values: $values, onResource: onResource)
            OperitImageGuide(values: values, side: side).frame(height: 130)
                .accessibilityIdentifier("operit.image.guide." + side)
            ForEach([("left", "左"), ("top", "上"), ("right", "右"), ("bottom", "下")], id: \.0) { entry in
                OperitSlider(title: "裁剪" + entry.1, key: prefix + "crop_" + entry.0, range: 0...0.45, step: 0.01, values: $values)
            }
            ForEach([("repeat_start", "横向重复起点"), ("repeat_end", "横向重复终点"), ("repeat_y_start", "纵向重复起点"), ("repeat_y_end", "纵向重复终点")], id: \.0) { entry in
                OperitSlider(title: entry.1, key: prefix + entry.0, range: entry.0.hasSuffix("end") ? 0.06...0.95 : 0.05...0.9, step: 0.01, values: $values)
            }
            OperitSlider(title: "图片缩放", key: prefix + "scale", range: 0.2...3, step: 0.05, values: $values)
            OperitSlider(title: "内容左边距", key: side == "user" ? "bubble_content_padding_left" : "bubble_ai_content_padding_left", range: 0...32, step: 1, values: $values)
            OperitSlider(title: "内容右边距", key: side == "user" ? "bubble_content_padding_right" : "bubble_ai_content_padding_right", range: 0...32, step: 1, values: $values)
        }
    }
    private func toggle(_ title: String, _ key: String) -> some View { OperitToggle(title: title, key: key, values: $values) }
    private func color(_ title: String, _ key: String) -> some View { OperitColorField(title: title, key: key, values: $values) }
    private func glass(_ prefix: String) -> some View {
        VStack {
            toggle("液态玻璃（原生材质）", prefix + "_liquid_glass")
            toggle("水玻璃（原生材质）", prefix + "_water_glass")
        }
    }
}
