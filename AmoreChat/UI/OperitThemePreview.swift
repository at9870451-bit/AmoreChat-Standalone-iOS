// Operit composite preview adaptation; LGPL-3.0-only; a3613c86176c555dce34e0274c997e3ffdc4ad3e.
import SwiftUI
import UIKit

struct OperitThemePreview: View {
    let document: ThemeJSONValue
    private var config: ThemeConfig { (ThemeProtocol.decode(document)?.0 ?? .default).resolvingOperit() }
    var body: some View {
        let c = config
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "line.3.horizontal")
                Text(c.operit?.string("custom_chat_title").isEmpty == false ? c.operit!.string("custom_chat_title") : "实时预览").font(.subheadline.weight(.semibold))
                Spacer(); Image(systemName: "plus.message")
            }.foregroundStyle(ThemeComposerAppearance.color(c.navigation?.fg, .primary))
                .padding(9).background(ThemeComposerAppearance.color(c.navigation?.bg, .clear))
            HStack {
                Spacer(minLength: 30)
                if let o = c.operit { OperitAvatar(values: o, user: true).frame(width: 26, height: 26) }
                UserMessageBubble(source: "你好！这是用户消息。", maximumWidth: 250, bubble: c.userBubble, operit: c.operit)
            }
            HStack(alignment: .top) {
                if let o = c.operit { OperitAvatar(values: o, user: false).frame(width: 26, height: 26) }
                RichTextView(source: "这是 AI 回复，字体、气泡和背景会实时合成。", isPlainText: false, assistantBubble: c.assistantBubble, operit: c.operit)
            }
            HStack {
                if c.operit?.string("input_style") == "classic" { Image(systemName: "plus.circle") }
                Text("输入消息…").font(OperitRuntime.font(14, values: c.operit)).foregroundStyle(.secondary)
                Spacer(); Image(systemName: "mic"); Image(systemName: "arrow.up.circle.fill")
            }.padding(12).background {
                if let o = c.operit, o.bool("chat_input_transparent"), o.bool("chat_input_water_glass") || o.bool("chat_input_liquid_glass") {
                    OperitGlass(water: o.bool("chat_input_water_glass"), radius: o.bool("chat_input_floating") ? 24 : 8)
                } else { ThemeComposerAppearance(original: c.inputBar).layer(defaultBackground: Color(uiColor: .secondarySystemBackground), defaultBorder: .gray.opacity(0.3)) }
            }
        }.padding(12).background { ThemeCanvas(page: "chat", preview: c) }
            .clipShape(RoundedRectangle(cornerRadius: 20))
            .overlay { RoundedRectangle(cornerRadius: 20).stroke(.secondary.opacity(0.15)) }
            .environment(\.colorScheme, c.operit?.appearance == .dark ? .dark : .light)
            .accessibilityIdentifier("operit.theme.preview")
    }
}

struct OperitImageGuide: View {
    let values: OperitThemeValues
    let side: String
    var body: some View {
        let key = "bubble_\(side)_image_"
        GeometryReader { proxy in
            if let url = ThemeManager.shared.ownedURL(values.string(key + "uri")), let image = UIImage(contentsOfFile: url.path) {
                Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
                Path { path in
                    for x in [values.float(key + "repeat_start"), values.float(key + "repeat_end")] {
                        path.move(to: CGPoint(x: proxy.size.width * x, y: 0)); path.addLine(to: CGPoint(x: proxy.size.width * x, y: proxy.size.height))
                    }
                    for y in [values.float(key + "repeat_y_start"), values.float(key + "repeat_y_end")] {
                        path.move(to: CGPoint(x: 0, y: proxy.size.height * y)); path.addLine(to: CGPoint(x: proxy.size.width, y: proxy.size.height * y))
                    }
                }.stroke(.red.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [4]))
            }
        }.clipped().accessibilityLabel("图片源图与重复区域")
    }
}
