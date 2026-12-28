import SwiftUI
import PhotosUI
import UIKit
import ImageIO

@MainActor
struct ThemeFieldEditor: View {
    @Binding var document: ThemeJSONValue
    @Binding var changed: Bool
    @State private var zone = "background"
    @State private var group = ""
    @State private var mode = "default"
    @State private var image: PhotosPickerItem?
    @State private var uploading = false
    @State private var uploadMessage = ""
    private var manager: ThemeManager { ThemeManager.shared }
    private let zones = [("background","背景"),("userBubble","用户气泡"),("assistantBubble","AI 气泡"),
                         ("inputBar","输入框"),("controls","功能按钮"),("labels","功能标签"),("chrome","导航与卡片"),("effects","节日与动画")]
    private let states = [("default","默认"),("focus","聚焦"),("typing","输入中"),("expanded","展开"),("sending","发送中"),
                          ("recording","录音"),("call","通话配置"),("keyboard","键盘")]
    private let actions = [("attach","附件"),("send","发送"),("voice","语音"),("call","电话配置"),("thinking","思考"),("search","搜索"),("image","图片"),("file","文件")]
    private let weights = [("regular","标准"),("medium","中等"),("semibold","半粗"),("bold","加粗")]
    private let colors = [("bg","背景"),("fg","文字"),("borderColor","边框"),("shadowColor","阴影")]

    private var config: ThemeConfig { ThemeProtocol.decode(document)?.0 ?? .default }
    private var path: [String] {
        switch zone {
        case "background": group.isEmpty ? [zone] : [zone,"perPage",group]
        case "inputBar": group.isEmpty ? [zone] : [zone,"states",group]
        case "controls": ["inputBar","buttons",group.isEmpty ? "attach" : group]
        case "labels": ["inputBar","labels",group.isEmpty ? "thinking" : group]
        case "effects": ["animations",group.isEmpty ? "snow" : group]
        case "chrome":
            switch group {
            case "drawer", "bottom": ["navigation",group]
            case "avatar", "actionBar": ["cards",group]
            case "floating": ["buttons",group]
            case "cards", "icons", "typography", "glassEffect": [group]
            default: ["navigation"]
            }
        default: [zone]
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ThemeLivePreview(config: config, state: mode)
            choice("预览状态", value: $mode, options: states)
            TextField("我的主题名称", text: textBinding(["themeName"], fallback: "我的主题"))
                .textFieldStyle(.roundedBorder)
            choice("编辑分区", value: $zone, options: zones)
            panel.padding(12).background(ChatTheme.surface, in: RoundedRectangle(cornerRadius: 16))
        }.padding(16).foregroundStyle(ChatTheme.text)
            .onChange(of: zone) { _,_ in group = "" }
            .onChange(of: image) { _,item in
                guard let item else { return }
                let selected = path, changesBackground = zone == "background"
                uploading = true
                Task {
                    defer { uploading = false; image = nil }
                    do {
                        guard let data = try await item.loadTransferable(type: Data.self),
                              data.count <= 20 * 1024 * 1024,
                              let jpeg = await Task.detached(priority: .utility, operation: { Self.jpeg(data) }).value
                        else { uploadMessage = "无法读取图片或图片过大。"; return }
                        let url = try manager.saveImageLocally(jpeg)
                        set(.string(url), at: selected + ["imageUrl"])
                        if changesBackground { set(.string("image"), at: selected + ["type"]) }
                        uploadMessage = "图片已保存在本机。"
                    } catch { uploadMessage = "图片未能保存在本机，请检查图片格式与大小。" }
                }
            }
    }

    @ViewBuilder private var panel: some View {
        switch zone {
        case "background":
            choice("页面", value: $group, options: [("","全局"),("chat","聊天"),("sidebar","抽屉"),("settings","设置")])
            choice("填充", value: textBinding(path+["type"], fallback: "color"), options: [("color","纯色"),("gradient","渐变"),("image","图片")])
            color("color", "背景色")
            if string(path+["type"]) == "gradient" {
                ColorPicker("渐变起点", selection: stop(0)); ColorPicker("渐变终点", selection: stop(1))
                number("angle", "渐变角度", 0...360, 90)
            }
            number("alpha", "透明度", 0...1, 1); number("blur", "模糊程度", 0...64, 0)
            number("scale", "图片缩放", 1...3, 1); number("cropX", "横向裁剪", 0...1, 0.5); number("cropY", "纵向裁剪", 0...1, 0.5)
            choice("图片填充方式", value: textBinding(path+["fit"], fallback: "fill"), options: [("fill","铺满"),("fit","完整")])
            images
        case "userBubble", "assistantBubble":
            surface(); fontOptions()
            number("maxWidthRatio", "气泡最大宽度比例", 0.35...1, 0.8)
            number("paddingX", "横向内边距", 0...64, 12); number("paddingY", "纵向内边距", 0...64, 8)
            images
        case "inputBar":
            choice("输入样式状态", value: $group, options: [("","基础")]+states)
            surface(); number("blur", "模糊程度", 0...64, 0); number("glassAlpha", "玻璃透明度", 0...1, 1)
            number("height", "最小高度", 32...220, 44); number("bottomInset", "底部间距", 0...64, 10)
            number("paddingX", "横向内边距", 0...64, 16); number("paddingY", "纵向内边距", 0...64, 10)
            if group.isEmpty {
                color("placeholder", "占位文字"); color("caret", "光标"); color("innerBg", "入文本区底色")
                number("innerAlpha", "文本区域透明度", 0...1, 1); number("lineSpacing", "多行间距", 0...64, 0)
                fontOptions()
                choice("文字对齐", value: textBinding(path+["alignment"], fallback: "start"), options: [("start","开头"),("center","居中"),("end","末尾")])
                images
            }
        case "controls":
            choice("按钮", value: $group, options: actions)
            if group == "call" { Text("此版本没有 AI 电话控件，此项只保存配置。") .font(.caption) }
            color("bg", "背景"); color("icon", "图标颜色"); color("borderColor", "边框")
            number("iconSize", "图标尺寸", 10...32, 19); number("minSize", "按键尺寸", 44...64, 44); number("radius", "圆角", 0...64, 16)
            number("borderWidth", "边框粗细", 0...8, 0); number("alpha", "透明度", 0...1, 1)
            choice("图标形状", value: textBinding(path+["glyph"], fallback: "default"), options: [("default","原有"),("circle","圆形"),("star","星"),("heart","心"),("sparkle","闪光")])
            ForEach(["pressed","disabled"], id: \.self) { state in
                Text(state == "pressed" ? "按压" : "禁用").font(.caption.weight(.semibold))
                ColorPicker("背景", selection: paint(path+[state,"bg"])); ColorPicker("图标", selection: paint(path+[state,"icon"]))
                slider("透明度", path+[state,"alpha"], 0...1, state == "pressed" ? 0.85 : 0.42)
            }
        case "labels":
            choice("标签", value: $group, options: [("thinking","深度思考"),("search","智能搜索")])
            ForEach([("bg","背景"),("fg","文字"),("icon","图标"),("onBg","选中背景"),("onFg","选中文字"),("onIcon","选中图标"),("borderColor","边框")], id: \.0) { key, title in color(key,title) }
            number("radius", "圆角", 0...64, 16); number("borderWidth", "边框粗细", 0...8, 0.8)
            number("gap", "图标间距", 0...64, 5); number("alpha", "透明度", 0...1, 1)
        case "chrome": chromePanel
        default:
            choice("装饰", value: $group, options: [("snow","飘雪"),("fireworks","烟花"),("splash","启动装饰")])
            Toggle("启用", isOn: toggle(path+["enabled"]))
            if group == "splash" {
                choice("节日", value: textBinding(path+["festival"], fallback: "christmas"), options: [("christmas","圣诞"),("spring","春节")])
                images
            } else { number("density", "粒子密度", 1...48, 24); number("speed", "动画速度", 0.25...3, 1) }
        }
    }

    private var chromePanel: some View {
        VStack(alignment: .leading) {
            choice("组件", value: $group, options: [("","顶部导航"),("drawer","抽屉"),("bottom","底部栏"),("cards","卡片"),
                ("avatar","头像"),("actionBar","操作栏"),("floating","悬浮按钮"),("icons","图标"),("typography","字体"),("glassEffect","毛玻璃")])
            switch group {
            case "icons": color("tint", "图标颜色"); number("size", "图标大小", 10...32, 20)
            case "typography":
                color("fg", "正文色"); color("muted", "辅助字色")
                number("titleSize", "标题字号", 10...36, 22); number("bodySize", "正文字号", 10...36, 16.5)
                number("captionSize", "辅助字号", 10...36, 12); number("lineHeight", "行高倍率", 1...2.5, 1.28)
                choice("字体", value: textBinding(path+["fontFamily"], fallback: "sans-serif"), options: [("sans-serif","系统"),("serif","衬线"),("monospace","等宽")])
            case "glassEffect":
                Toggle("启用毛玻璃", isOn: toggle(path+["enabled"])); color("tint", "色调")
                number("alpha", "透明度", 0...1, 1); number("blur", "模糊", 0...64, 0)
            default: surface(); color("divider", "分割线"); number("titleSize", "标题字号", 10...36, 17)
            }
        }
    }

    private var images: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let url = string(path+["imageUrl"]) {
                ThemeImageLayer(raw: url, bundledName: nil, fit: false, alpha: 1, blur: 0).frame(height: 76)
                Button("移除图片") { set(nil, at: path+["imageUrl"]) }
            }
            PhotosPicker(uploading ? "图片保存中…" : "选择图片并保存在本机", selection: $image, matching: .images)
                .disabled(uploading)
            Text("图片仅保存在本机，不会上传到云端。")
                .font(.caption).foregroundStyle(ChatTheme.muted)
            if !uploadMessage.isEmpty { Text(uploadMessage).font(.caption) }
        }
    }

    @ViewBuilder private func surface() -> some View {
        ForEach(colors, id: \.0) { key, title in color(key,title) }
        number("radius", "圆角", 0...64, 18); number("borderWidth", "边框粗细", 0...8, 0)
        number("alpha", "透明度", 0...1, 1); number("shadow", "阴影强度", 0...64, 0)
    }

    @ViewBuilder private func fontOptions() -> some View {
        number("fontSize", "文字大小", 10...36, 16.5)
        choice("字重", value: textBinding(path+["fontWeight"], fallback: "regular"), options: weights)
    }

    private func choice(_ title: String, value: Binding<String>, options: [(String,String)]) -> some View {
        Picker(title, selection: value) { ForEach(options, id: \.0) { key, text in Text(text).tag(key) } }
            .pickerStyle(.menu).frame(maxWidth: .infinity, alignment: .leading)
    }
    private func color(_ key: String, _ title: String) -> some View {
        HStack {
            ColorPicker(title, selection: paint(path+[key]), supportsOpacity: true)
            if value(path+[key]) != nil { Button("默认") { set(nil, at: path+[key]) }.font(.caption) }
        }
    }
    private func number(_ key: String, _ title: String, _ range: ClosedRange<Double>, _ fallback: Double) -> some View {
        slider(title, path+[key], range, fallback)
    }
    private func slider(_ label: String, _ field: [String], _ range: ClosedRange<Double>, _ fallback: Double) -> some View {
        let binding = Binding(get: { ThemeProtocol.clamped(numberValue(field), range, fallback: fallback) }, set: { set(.number($0), at: field) })
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label); Spacer(); Text(binding.wrappedValue.formatted(.number.precision(.fractionLength(0...2))))
                if value(field) != nil { Button("默认") { set(nil, at: field) } }
            }.font(.caption)
            Slider(value: binding, in: range).accessibilityLabel(label)
        }
    }
    private func stop(_ index: Int) -> Binding<Color> {
        let key = path + ["colors"]
        func values() -> [ThemeJSONValue] { if case let .array(arr)? = value(key), arr.count >= 2 { return arr }; return [.string("#1D3557"),.string("#457B9D")] }
        return Binding(get: {
            if case let .string(raw) = values()[index] { return ThemeComposerAppearance.color(raw,.white) }
            return .white
        }, set: { color in var arr = values(); arr[index] = .string(color.hexString); set(.array(arr), at: key) })
    }
    private func toggle(_ key: [String]) -> Binding<Bool> {
        Binding(get: { if case let .bool(flag)? = value(key) { return flag }; return false }, set: { set(.bool($0), at: key) })
    }
    private func paint(_ key: [String]) -> Binding<Color> {
        Binding(get: { ThemeComposerAppearance.color(string(key), .white) }, set: { set(.string($0.hexString), at: key) })
    }
    private func textBinding(_ key: [String], fallback: String) -> Binding<String> {
        Binding(get: { string(key) ?? fallback }, set: { set(.string(String($0.prefix(80))), at: key) })
    }
    private func numberValue(_ key: [String]) -> Double? {
        switch value(key) { case let .number(n)?: n; case let .integer(n)?: Double(n); default: nil }
    }
    private func string(_ key: [String]) -> String? { if case let .string(raw)? = value(key) { return raw }; return nil }
    private func value(_ key: [String]) -> ThemeJSONValue? { key.reduce(Optional(document)) { root,k in root?.dictionary?[k] } }
    private func set(_ v: ThemeJSONValue?, at keys: [String]) {
        func updated(_ root: ThemeJSONValue?, _ path: ArraySlice<String>) -> ThemeJSONValue? {
            guard let first = path.first else { return v }
            var object = root?.dictionary ?? [:]
            object[first] = updated(object[first],path.dropFirst())
            return .object(object)
        }
        document = updated(document, ArraySlice(keys)) ?? .object([:]); changed = true
    }
    nonisolated private static func jpeg(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { return nil }
        return UIImage(cgImage: image).jpegData(compressionQuality: 0.9)
    }
}

@MainActor private struct ThemeLivePreview: View {
    let config: ThemeConfig
    let state: String
    @State private var draft = ""
    @State private var thinking = true
    @State private var search = false
    var body: some View {
        let input = ThemeComposerAppearance(original: config.inputBar, navigation: config.navigation?.bottom, active: [state])
        VStack(alignment: .leading, spacing: 9) {
            Text("聊天实时预览").font(.headline)
                .foregroundStyle(ThemeComposerAppearance.color(config.navigation?.fg, ChatTheme.text))
                .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                .background(ThemeComposerAppearance.color(config.navigation?.bg, .clear))
            HStack { Spacer(); Text("今天想聊什么？").modifier(ThemedMessageBubbleStyle(bubble: config.userBubble, isUser: true, showsMotif: false)) }
            HStack { Text("你好！这里是主题预览，不会发送给模型。").modifier(ThemedMessageBubbleStyle(bubble: config.assistantBubble,isUser: false, showsMotif: false)); Spacer() }
            VStack(alignment: .leading,spacing: 4) {
                TextField("输入消息…", text: $draft, prompt: Text("输入消息…").foregroundColor(
                    ThemeComposerAppearance.color(config.inputBar?.placeholder, .secondary)), axis: .vertical)
                    .lineLimit(1...3).frame(minHeight: min(120,input.textHeight))
                    .font(.system(size: CGFloat(ThemeProtocol.clamped(config.inputBar?.fontSize,10...36,fallback:16.5)),
                                  weight: ThemeComposerAppearance.weight(config.inputBar?.fontWeight)))
                    .multilineTextAlignment(input.alignment)
                    .lineSpacing(CGFloat(ThemeProtocol.clamped(config.inputBar?.lineSpacing,0...64,fallback:0)))
                    .foregroundStyle(ThemeComposerAppearance.color(config.inputBar?.fg,ChatTheme.text))
                    .tint(ThemeComposerAppearance.color(config.inputBar?.caret,ChatTheme.accent))
                    .background(ThemeComposerAppearance.color(config.inputBar?.innerBg,.clear)
                        .opacity(ThemeProtocol.clamped(config.inputBar?.innerAlpha,0...1,fallback:1)))
                ScrollView(.horizontal) {
                    HStack(spacing: 5) {
                        tag("深度思考", "atom", "thinking", $thinking)
                        tag("智能搜索", "globe", "search", $search)
                        previewAction("attach","plus.circle"); previewAction("voice","mic"); previewAction("send","arrow.up")
                    }
                }.scrollIndicators(.hidden)
            }.padding(.horizontal,min(24,input.horizontal)).padding(.vertical,CGFloat(input.paddingY ?? 6))
                .background { input.layer(defaultBackground: ChatTheme.surface, defaultBorder: ChatTheme.line) }
        }.padding(12)
            .background { ZStack { ThemeCanvas(preview:config); ThemeAmbientOverlay(preview:config.animations ?? .init()) } }
            .clipShape(RoundedRectangle(cornerRadius: 16))
    }
    private func previewAction(_ name: String, _ glyph: String) -> some View {
        let token = config.inputBar?.buttons?[name]
        return Button {} label: { Image(systemName: ThemeComposerButtonStyle.symbol(token?.glyph,fallback:glyph)) }
            .buttonStyle(ThemeComposerButtonStyle(token:token,baseTint:ChatTheme.text))
    }
    private func tag(_ title: String,_ icon: String,_ key: String,_ selected: Binding<Bool>) -> some View {
        let token = config.inputBar?.labels?[key]
        let button = config.inputBar?.buttons?[key]
        let on = selected.wrappedValue
        return Button { selected.wrappedValue.toggle() } label: {
            HStack(spacing: CGFloat(ThemeProtocol.clamped(token?.gap,0...64,fallback:5))) {
                Image(systemName: ThemeComposerButtonStyle.symbol(button?.glyph,fallback:icon))
                    .font(.system(size: CGFloat(ThemeProtocol.clamped(button?.iconSize,10...32,fallback:16))))
                    .foregroundStyle(ThemeComposerAppearance.color(on ? token?.onIcon : token?.icon, ChatTheme.accent))
                Text(title).fixedSize()
            }.font(.caption).foregroundStyle(ThemeComposerAppearance.color(on ? token?.onFg : token?.fg,ChatTheme.text))
                .padding(8).background(ThemeComposerAppearance.color(on ? token?.onBg : token?.bg,ChatTheme.raised),
                    in: RoundedRectangle(cornerRadius: CGFloat(ThemeProtocol.clamped(token?.radius,0...64,fallback:12))))
                .overlay { RoundedRectangle(cornerRadius: CGFloat(ThemeProtocol.clamped(token?.radius,0...64,fallback:12)))
                    .strokeBorder(ThemeComposerAppearance.color(token?.borderColor, .clear), lineWidth: 0.8) }
                .opacity(ThemeProtocol.clamped(token?.alpha,0...1,fallback:1))
        }.buttonStyle(.plain)
    }
}
