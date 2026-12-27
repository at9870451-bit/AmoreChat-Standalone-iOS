// Operit composite preview adaptation; LGPL-3.0-only; a3613c86176c555dce34e0274c997e3ffdc4ad3e.
import SwiftUI
import UIKit

struct OperitThemePreview: View {
    let document: ThemeJSONValue
    private var config: ThemeConfig { (ThemeProtocol.decode(document)?.0 ?? .default).resolvingOperit() }
    var body: some View {
        let c = config
        let input = ThemeComposerAppearance(original: c.inputBar, navigation: c.navigation?.bottom)
        let presentation = ThemeComposerPresentation(values: c.operit)
        let customBar = c.operit?.booleans["use_custom_app_bar_color"] == true && c.operit?.hex("custom_app_bar_color") != nil && c.operit?.bool("toolbar_transparent") != true && c.operit?.bool("chat_header_transparent") != true
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "line.3.horizontal")
                Text(c.operit?.string("custom_chat_title").isEmpty == false ? c.operit!.string("custom_chat_title") : "实时预览").font(.subheadline.weight(.semibold))
                Spacer(); Image(systemName: "plus.message")
            }.foregroundStyle(ThemeComposerAppearance.color(c.navigation?.fg, .primary))
                .padding(9).background { if customBar { ThemeComposerAppearance.color(c.navigation?.bg, .clear) } }
            HStack(alignment: .top) {
                Spacer(minLength: 30)
                UserMessageBubble(source: "你好！这是用户消息。", maximumWidth: 250, bubble: c.userBubble, operit: c.operit, showsThemeMotif: false)
                if let o = c.operit, o.messageShowsAvatar(user: true) { OperitAvatar(values: o, user: true) }
            }
            HStack(alignment: .top) {
                if let o = c.operit, o.messageShowsAvatar(user: false) { OperitAvatar(values: o, user: false) }
                RichTextView(source: "这是 AI 回复，字体、气泡和背景会实时合成。", isPlainText: false, assistantBubble: c.assistantBubble, operit: c.operit, showsThemeMotif: false)
            }
            Group {
                switch presentation.layout {
                case .original:
                    VStack(alignment: .leading, spacing: 4) {
                        previewEntry(input, values: c.operit)
                        HStack(spacing: 7) {
                            previewModes
                            Spacer(minLength: 0)
                            previewAttachment
                            previewSend
                        }.frame(minHeight: 44)
                    }
                case .classic:
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) {
                            previewEntry(input, values: c.operit).frame(maxWidth: .infinity)
                            previewAttachment
                            previewSend
                        }
                        previewModes.frame(maxWidth: .infinity, alignment: .leading)
                    }
                case .agent:
                    VStack(alignment: .leading, spacing: 8) {
                        previewEntry(input, values: c.operit).frame(maxWidth: .infinity, alignment: .leading)
                        previewModes.frame(maxWidth: .infinity, alignment: .leading)
                        HStack(spacing: 0) {
                            Label("选择模型", systemImage: "chevron.down")
                                .font(.subheadline).lineLimit(1).frame(minHeight: 44)
                            Spacer(minLength: 0)
                            previewAttachment
                            previewSend
                        }.frame(minHeight: 44)
                    }
                }
            }
            .padding(.horizontal, min(32, input.horizontal))
            .padding(.top, min(24, CGFloat(input.paddingY ?? 13)))
            .padding(.bottom, min(24, CGFloat(input.paddingY ?? 8)))
            .background {
                if presentation.waterGlass || presentation.liquidGlass {
                    OperitGlass(water: presentation.waterGlass, radius: input.radius)
                } else { input.layer(defaultBackground: Color(uiColor: .secondarySystemBackground), defaultBorder: .gray.opacity(0.3)) }
            }
            .padding(.horizontal, presentation.horizontalInset)
            .padding(.bottom, presentation.bottomInset(appearance: input, safeArea: 0))
        }.padding(12).background { ThemeCanvas(page: "chat", preview: c) }
            .clipShape(RoundedRectangle(cornerRadius: 20))
            .overlay { RoundedRectangle(cornerRadius: 20).stroke(.secondary.opacity(0.15)) }
            .environment(\.colorScheme, c.operit?.appearance == .dark ? .dark : .light)
            .allowsHitTesting(false)
            .accessibilityIdentifier("operit.theme.preview")
    }

    private func previewEntry(_ input: ThemeComposerAppearance, values: OperitThemeValues?) -> some View {
        Text("输入消息…").font(OperitRuntime.font(14, values: values)).foregroundStyle(.secondary)
            .frame(minHeight: input.textHeight, alignment: .topLeading)
    }
    private var previewModes: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 7) {
                Text("深度思考").fixedSize()
                Text("智能搜索").fixedSize()
            }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 0) {
                Text("深度思考").frame(minHeight: 44)
                Text("智能搜索").frame(minHeight: 44)
            }
        }.font(.caption).frame(minHeight: 44)
    }
    private var previewAttachment: some View {
        Image(systemName: "plus.circle").frame(width: 44, height: 44)
    }
    private var previewSend: some View {
        Image(systemName: "mic").frame(width: 44, height: 44)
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
