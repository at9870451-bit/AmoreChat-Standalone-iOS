// Operit native editor controls; LGPL-3.0-only; a3613c86176c555dce34e0274c997e3ffdc4ad3e.
import SwiftUI
import UIKit

struct OperitSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            content
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }
}
struct OperitToggle: View {
    let title: String
    let key: String
    @Binding var values: OperitThemeValues
    var body: some View {
        Toggle(title, isOn: Binding(get: { values.bool(key) }, set: { values.setToggle(key, $0) }))
            .accessibilityIdentifier(key == "use_system_theme" ? "operit.theme.system" : "operit." + key)
    }
}
struct OperitChoice: View {
    let title: String
    let key: String
    let options: [(String, String)]
    @Binding var values: OperitThemeValues
    var body: some View {
        Picker(title, selection: Binding(get: { values.string(key) }, set: { values.strings[key] = $0 })) {
            ForEach(options, id: \.0) { option in
                Text(option.1).tag(option.0).accessibilityIdentifier("operit.option." + key + "." + option.0)
            }
        }.accessibilityIdentifier(key == "use_system_theme" ? "operit.theme.system" : "operit." + key)
    }
}
struct OperitSlider: View {
    let title: String
    let key: String
    let range: ClosedRange<Double>
    let step: Double
    @Binding var values: OperitThemeValues
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack { Text(title); Spacer(); Text(values.bounded(key, range), format: .number.precision(.fractionLength(0...2))).foregroundStyle(.secondary) }
            Slider(value: Binding(get: { values.bounded(key, range) }, set: { values.floats[key] = $0 }), in: range, step: step)
                .accessibilityIdentifier("operit.slider." + key)
        }
    }
}
struct OperitColorField: View {
    let title: String
    let key: String
    @Binding var values: OperitThemeValues
    @State private var hex = ""
    @State private var showNativeColor = false
    @FocusState private var hexFocused: Bool
    @AppStorage("operit.recentColors.v1") private var recent = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                dismissHexKeyboard(); showNativeColor = true
            } label: {
                HStack {
                    Text(title).foregroundStyle(.primary)
                    Spacer()
                    Circle().fill(ThemeColor.parse(values.hex(key), fallback: .accentColor))
                        .frame(width: 28, height: 28)
                        .overlay { Circle().strokeBorder(.secondary.opacity(0.4), lineWidth: 1) }
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("operit.color." + key)
                .accessibilityLabel(title).accessibilityValue(values.hex(key) ?? "自动")
                .sheet(isPresented: $showNativeColor) {
                    OperitNativeColorPicker(title: title, selection: Binding(get: {
                        ThemeColor.parse(values.hex(key), fallback: .accentColor)
                    }, set: { color in rememberColor(color.hexString) }), onDone: { showNativeColor = false })
                }
            HStack {
                TextField("#RRGGBB / #RRGGBBAA", text: $hex).textInputAutocapitalization(.characters).autocorrectionDisabled()
                    .focused($hexFocused)
                    .submitLabel(.done).onSubmit(confirmHex)
                    .font(.system(.footnote, design: .monospaced))
                    .accessibilityIdentifier("operit.hex." + key)
                Button("确认", action: confirmHex).font(.footnote).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    .accessibilityIdentifier("operit.hex.apply." + key)
                Button("自动") { values.ints.removeValue(forKey: key); hex = ""; dismissHexKeyboard() }.font(.footnote)
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    .accessibilityIdentifier("operit.hex.auto." + key)
            }
            if !recent.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack { ForEach(recent.split(separator: ",").map(String.init), id: \.self) { raw in
                        Button { values.setHex(raw, key); hex = raw } label: {
                            Circle().fill(ThemeColor.parse(raw, fallback: .clear)).frame(width: 27, height: 27).overlay { Circle().stroke(.secondary.opacity(0.3)) }
                        }.accessibilityLabel("最近颜色 " + raw)
                            .accessibilityIdentifier("operit.color.recent." + key + "." + raw)
                    } }
                }
            }
        }.onAppear { hex = values.hex(key) ?? "" }
            .onChange(of: values.ints[key]) { _, _ in hex = values.hex(key) ?? "" }
    }
    private func rememberColor(_ color: String) {
        values.setHex(color, key); hex = color
        var colors = recent.split(separator: ",").map(String.init).filter { $0 != color }
        colors.insert(color, at: 0); recent = colors.prefix(14).joined(separator: ",")
    }
    private func confirmHex() {
        dismissHexKeyboard()
        if ThemeProtocol.validColor(hex) { values.setHex(hex, key) }
        else if hex.count == 4, hex.first == "#" {
            let expanded = "#" + hex.dropFirst().map { String(repeating: String($0), count: 2) }.joined()
            if ThemeProtocol.validColor(expanded) { values.setHex(expanded, key); hex = expanded }
        }
        dismissHexKeyboard()
    }
    private func dismissHexKeyboard() {
        hexFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        // A color mutation can rebuild the preview in the same transaction.
        DispatchQueue.main.async {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }
}
struct OperitResourceField: View {
    let title: String
    let key: String
    @Binding var values: OperitThemeValues
    var photos = true
    let onResource: (String, Bool) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.medium))
            if !values.string(key).isEmpty {
                Text(URL(string: values.string(key))?.lastPathComponent ?? "本机资源").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .accessibilityIdentifier("operit.resource.name." + key)
            }
            HStack {
                if photos { Button("从照片选择") { onResource(key, true) }.accessibilityIdentifier("operit.resource.photos." + key) }
                Button("从文件选择") { onResource(key, false) }.accessibilityIdentifier("operit.resource.files." + key)
                if !values.string(key).isEmpty { Button("移除") { values.strings[key] = "" }.accessibilityIdentifier("operit.resource.remove." + key) }
            }.font(.subheadline).buttonStyle(.bordered)
        }
    }
}
struct OperitFontFields: View {
    @Binding var values: OperitThemeValues
    let prefix: String
    let title: String
    let onResource: (String, Bool) -> Void
    var body: some View {
        OperitSection(title) {
            OperitToggle(title: "启用自定义字体", key: prefix + "use_custom_font", values: $values)
            if values.bool(prefix + "use_custom_font") {
                OperitChoice(title: "来源", key: prefix + "font_type", options: [("system", "系统字体"), ("file", "本机字体文件")], values: $values)
                if values.string(prefix + "font_type") == "file" {
                    OperitResourceField(title: "TTF / OTF / TTC", key: prefix + "custom_font_path", values: $values, photos: false, onResource: onResource)
                } else {
                    OperitChoice(title: "字体", key: prefix + "system_font_name", options: [("default", "系统默认"), ("serif", "衬线"), ("sans-serif", "无衬线"), ("monospace", "等宽"), ("cursive", "手写")], values: $values)
                }
            }
        }
    }
}
