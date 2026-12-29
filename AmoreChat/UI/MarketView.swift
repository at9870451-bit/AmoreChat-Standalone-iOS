import SwiftUI
import PhotosUI
import UIKit
import ImageIO
import UniformTypeIdentifiers

/// 市场：公开浏览免登录，上传走已有账号 Bearer。列表/下载匿名。
@MainActor
struct MarketView: View {
    @Bindable var controller: ChatController
    /// 底部 tab 内嵌时隐藏「关闭」；sheet 入口保持原样。
    var embedded = false
    /// 内嵌时注入新会话后切回会话 tab（sheet 时走 dismiss）。
    var onOpenChat: (() -> Void)? = nil
    @Environment(BackendAuthStore.self) private var backend
    @Environment(\.dismiss) private var dismiss
    @State private var kind: MarketKind? = nil
    @State private var selectedTag: String? = nil
    @State private var query = ""
    @State private var items: [MarketItem] = []
    /// 标签聚合来源：最近一次「推荐+无搜索」的全量列表，避免切分类后标签栏消失。
    @State private var tagSource: [MarketItem] = []
    @State private var loading = true
    @State private var error: String?
    @State private var showingUpload = false
    @State private var showingSearch = false
    @State private var detail: MarketItem?
    @State private var notice: String?
    @State private var task: Task<Void, Never>?
    @State private var limit: Int64 = 25 * 1024 * 1024
    @State private var hotIndex = 0
    private let client = MarketClient()

    private var maxUpload: Int64 { min(limit, 1_073_741_824) }
    private static let hotWords = ["搜人设、世界书…", "试试搜「温柔」", "搜个世界书看看",
                                   "找找「校园」人设", "搜「古风」试试", "今天想聊谁？"]

    private var textColor: Color { AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text }
    private var mutedColor: Color { AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted }
    private var accentColor: Color { AmoreThemed.isActive ? AmoreThemed.accentText : ChatTheme.accent }
    private var primaryColor: Color { AmoreThemed.isActive ? AmoreThemed.primary : ChatTheme.accent }
    private var fieldColor: Color {
        if AmorePink.isActive { return Color.white.opacity(0.96) }
        if AmoreThemed.isActive { return AmoreThemed.fieldBackground.opacity(0.96) }
        return ChatTheme.surface
    }

    /// 从 items 的 tags 聚合的标签分类（按出现次数降序，最多 12 个）。
    private var aggregatedTags: [String] {
        var counts: [String: Int] = [:]
        for item in tagSource {
            for tag in item.displayTags where !tag.isEmpty { counts[tag, default: 0] += 1 }
        }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(12).map(\.key)
    }

    private var displayedItems: [MarketItem] {
        guard let selectedTag else { return items }
        return items.filter { $0.displayTags.contains(selectedTag) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    headerRow
                    categoryBar
                    if let error {
                        HStack(spacing: 10) {
                            Text(error).font(.footnote).foregroundStyle(.red)
                            Spacer(minLength: 0)
                            Button("重试") { reload() }.font(.footnote.weight(.semibold))
                        }
                        .padding(.horizontal, 18)
                    }
                    if loading && items.isEmpty {
                        ProgressView().frame(maxWidth: .infinity).padding(.vertical, 48)
                    } else if displayedItems.isEmpty && !loading {
                        ContentUnavailableView("暂无公开内容", systemImage: "books.vertical",
                            description: Text("换个分类或搜索词试试，也可以上传自己的人设或世界书。"))
                            .padding(.vertical, 32)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 260), spacing: 12)],
                                  spacing: 12) {
                            ForEach(displayedItems) { item in
                                Button { detail = item } label: { card(item) }
                                    .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 18)
                    }
                    // 底部留白，避免最后一行被底部 tab 压住。
                    Color.clear.frame(height: 72)
                }
                .padding(.top, 8)
            }
            .refreshable { await load() }
            .navigationTitle("市场")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !embedded {
                    ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                }
            }
            .amoreThemedSheet()
            .task {
                if let config = try? await client.config(), config.maxUploadBytes >= 1_048_576 {
                    limit = config.maxUploadBytes
                }
                await load()
            }
            .task {
                // 搜索占位热词轮换。
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(3))
                    if query.isEmpty {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            hotIndex = (hotIndex + 1) % Self.hotWords.count
                        }
                    }
                }
            }
            .onDisappear { task?.cancel() }
            .sheet(isPresented: $showingSearch) {
                MarketSearchView(suggestions: searchSuggestions) { word in
                    query = word
                    reload()
                }
            }
            .sheet(isPresented: $showingUpload) {
                MarketUploadView(client: client, maxBytes: maxUpload) {
                    showingUpload = false
                    notice = "已上传并公开。"
                    reload()
                }
            }
            .sheet(item: $detail) { item in
                MarketDetailView(item: item, controller: controller, client: client,
                                 onDismissAll: { dismiss() }, onOpenChat: onOpenChat,
                                 onDeleted: { reload() })
            }
            .alert("市场", isPresented: Binding(get: { notice != nil },
                                                set: { if !$0 { notice = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(notice ?? "") }
        }
    }

    private var searchSuggestions: [String] {
        var pool = ["温柔", "校园", "古风", "赛博", "治愈", "悬疑", "日常", "冒险",
                    "青梅竹马", "异世界", "职场", "星际"]
        for tag in aggregatedTags where !pool.contains(tag) { pool.append(tag) }
        return pool
    }

    /// 顶部搜索胶囊（占位轮换热词，右侧相机图标+「搜索」）+ 右上角「+ 上传」胶囊。
    private var headerRow: some View {
        HStack(spacing: 10) {
            Button { showingSearch = true } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(accentColor)
                    Text(query.isEmpty ? Self.hotWords[hotIndex] : query)
                        .foregroundStyle(query.isEmpty ? mutedColor : textColor)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "camera").foregroundStyle(mutedColor)
                    Text("搜索").font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(accentColor)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(fieldColor, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(AmoreThemed.isActive ? AmoreThemed.dash : ChatTheme.line,
                                           style: StrokeStyle(lineWidth: 1.5,
                                                              dash: AmoreThemed.dashPattern))
                }
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("搜索市场")
            if !query.isEmpty {
                Button { query = ""; reload() } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(mutedColor)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
            Button { showingUpload = true } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus").font(.system(size: 14, weight: .bold))
                    Text("上传").font(.system(size: 15, weight: .semibold))
                }
                .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.onPrimary : .white)
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(primaryColor, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("上传人设或世界书")
        }
        .padding(.horizontal, 18)
    }

    /// 分类横滑文字栏：推荐/人设/世界书/其他 + 标签分类，选中加粗放大。
    private var categoryBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 20) {
                categoryText("推荐", selected: kind == nil && selectedTag == nil) {
                    kind = nil; selectedTag = nil; reload()
                }
                ForEach(MarketKind.allCases, id: \.self) { value in
                    categoryText(value.title, selected: kind == value && selectedTag == nil) {
                        kind = value; selectedTag = nil; reload()
                    }
                }
                ForEach(aggregatedTags, id: \.self) { tag in
                    categoryText(tag, selected: selectedTag == tag) {
                        if selectedTag == tag { selectedTag = nil }
                        else {
                            selectedTag = tag
                            if kind != nil { kind = nil; reload() }
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 2)
        }
    }

    private func categoryText(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Text(title)
                    .font(.system(size: selected ? 18 : 15, weight: selected ? .bold : .regular))
                    .foregroundStyle(selected ? textColor : mutedColor)
                Capsule()
                    .fill(selected ? primaryColor : Color.clear)
                    .frame(width: 22, height: 3)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    /// 双列大封面卡：封面满幅圆角 24、底部渐变遮罩、左下名字+简介、标签 chips。
    @ViewBuilder
    private func card(_ item: MarketItem) -> some View {
        ZStack(alignment: .bottomLeading) {
            MarketCoverImage(urlString: item.coverUrl, kind: item.kind)
            LinearGradient(colors: [.clear, .black.opacity(0.72)],
                           startPoint: .center, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 4) {
                if !item.displayTags.isEmpty {
                    HStack(spacing: 5) {
                        ForEach(Array(item.displayTags.prefix(2)), id: \.self) { tag in
                            Text(tag)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(.white.opacity(0.24), in: Capsule())
                                .lineLimit(1)
                        }
                    }
                }
                Text(item.title)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .aspectRatio(0.72, contentMode: .fit)
        .clipShape(AmoreThemed.cardShape())
        .overlay(alignment: .topLeading) {
            Text(item.kind.title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(.black.opacity(0.48), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.4), lineWidth: 0.7))
                .padding(10)
                .accessibilityHidden(true)
        }
        .overlay {
            if AmoreThemed.isActive {
                AmoreThemed.cardShape()
                    .strokeBorder(AmoreThemed.dash.opacity(0.65),
                                  style: AmoreThemed.strokeStyle(lineWidth: 1.2))
                    .allowsHitTesting(false)
            }
        }
        .shadow(color: .black.opacity(AmoreThemed.isDark ? 0.35 : 0.12), radius: 6, y: 3)
        .contentShape(AmoreThemed.cardShape())
        .accessibilityLabel("\(item.title)，\(item.kind.title)")
    }

    private func reload() {
        task?.cancel()
        task = Task { await load() }
    }

    private func load() async {
        loading = true
        error = nil
        do {
            let fetched = try await client.list(kind: kind, query: query)
            items = fetched
            if kind == nil && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                tagSource = fetched
            }
        } catch is CancellationError {
            return
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }
}

/// 封面图异步加载 + 降采样缓存：滚动时只贴已解码小图，不卡列表。
private enum MarketCoverCache {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 80
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 20
        configuration.urlCache = URLCache(memoryCapacity: 8 * 1024 * 1024,
                                          diskCapacity: 48 * 1024 * 1024, directory: nil)
        return URLSession(configuration: configuration)
    }()

    static func image(url: URL) async -> UIImage? {
        let key = url.absoluteString as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              data.count <= 8 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 640,
              ] as CFDictionary) else { return nil }
        let image = UIImage(cgImage: cgImage)
        let cost = cgImage.width * cgImage.height * 4
        cache.setObject(image, forKey: key, cost: cost)
        return image
    }
}

/// 封面满幅图；无封面/加载中用主题渐变 + 图标占位。
struct MarketCoverImage: View {
    let urlString: String?
    let kind: MarketKind
    @State private var image: UIImage?

    private var placeholderColors: [Color] {
        if let palette = AmoreThemed.palette { return palette.gradient }
        switch kind {
        case .persona: return [Color(red: 0.45, green: 0.62, blue: 0.95),
                               Color(red: 0.62, green: 0.48, blue: 0.95)]
        case .worldbook: return [Color(red: 0.30, green: 0.68, blue: 0.58),
                                 Color(red: 0.42, green: 0.55, blue: 0.88)]
        case .other: return [Color(red: 0.55, green: 0.58, blue: 0.68),
                             Color(red: 0.42, green: 0.45, blue: 0.58)]
        }
    }

    private var symbol: String {
        switch kind {
        case .persona: return "person.crop.circle"
        case .worldbook: return "books.vertical"
        case .other: return "folder"
        }
    }

    var body: some View {
        Color.clear
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    ZStack {
                        LinearGradient(colors: placeholderColors,
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                        // 无封面只用类型图标占位：主题主图不再每张卡重复贴。
                        Image(systemName: symbol)
                            .font(.system(size: 44, weight: .light))
                            .foregroundStyle(.white.opacity(0.9))
                    }
                }
            }
            .clipped()
            .task(id: urlString) {
                image = nil
                guard let urlString, !urlString.isEmpty,
                      let url = BackendConfig.absoluteURL(urlString) else { return }
                image = await MarketCoverCache.image(url: url)
            }
            .accessibilityHidden(true)
    }
}

/// 搜索页：输入框 + 猜你想搜（两列、换一换）+ 历史记录（本地存、可清除）。
@MainActor
private struct MarketSearchView: View {
    let suggestions: [String]
    let onSearch: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var shuffleSeed = 0
    @State private var history: [String] = MarketSearchHistory.load()
    @FocusState private var focused: Bool

    private var textColor: Color { AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text }
    private var mutedColor: Color { AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted }
    private var accentColor: Color { AmoreThemed.isActive ? AmoreThemed.accentText : ChatTheme.accent }

    /// 按种子确定性打乱，换一换递增种子刷新一组。
    private var guessed: [String] {
        var pool = suggestions
        var seed = UInt64(shuffleSeed &+ 1) &* 0x9E3779B97F4A7C15
        func next() -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int(seed >> 33)
        }
        if pool.count > 1 {
            for index in stride(from: pool.count - 1, through: 1, by: -1) {
                pool.swapAt(index, next() % (index + 1))
            }
        }
        return Array(pool.prefix(8))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(accentColor)
                        TextField("搜人设、世界书…", text: $text)
                            .foregroundStyle(textColor)
                            .submitLabel(.search)
                            .focused($focused)
                            .onSubmit { submit(text) }
                        if !text.isEmpty {
                            Button { text = "" } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(mutedColor)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("清除输入")
                        }
                        Button("搜索") { submit(text) }
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(accentColor)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .background(AmorePink.isActive ? Color.white.opacity(0.96)
                                    : (AmoreThemed.isActive ? AmoreThemed.fieldBackground.opacity(0.96)
                                       : ChatTheme.surface),
                                in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(AmoreThemed.isActive ? AmoreThemed.dash : ChatTheme.line,
                                               style: StrokeStyle(lineWidth: 1.5,
                                                                  dash: AmoreThemed.dashPattern))
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("猜你想搜").font(.system(size: 17, weight: .bold))
                                .foregroundStyle(textColor)
                            Spacer()
                            Button {
                                withAnimation(.easeInOut(duration: 0.2)) { shuffleSeed += 1 }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                    Text("换一换")
                                }
                                .font(.system(size: 14))
                                .foregroundStyle(mutedColor)
                            }
                            .buttonStyle(.plain)
                        }
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12),
                                            GridItem(.flexible(), spacing: 12)],
                                  alignment: .leading, spacing: 14) {
                            ForEach(guessed, id: \.self) { word in
                                Button { submit(word) } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "magnifyingglass")
                                            .font(.system(size: 12))
                                            .foregroundStyle(mutedColor)
                                        Text(word).font(.system(size: 15))
                                            .foregroundStyle(textColor)
                                            .lineLimit(1)
                                        Spacer(minLength: 0)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("历史记录").font(.system(size: 17, weight: .bold))
                                .foregroundStyle(textColor)
                            Spacer()
                            if !history.isEmpty {
                                Button {
                                    MarketSearchHistory.clear()
                                    history = []
                                } label: {
                                    Image(systemName: "trash").foregroundStyle(mutedColor)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("清除历史记录")
                            }
                        }
                        if history.isEmpty {
                            Text("还没有搜索记录").font(.subheadline).foregroundStyle(mutedColor)
                        } else {
                            FlowChips(words: history) { word in submit(word) }
                        }
                    }
                }
                .padding(18)
            }
            .navigationTitle("搜索")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
            .amoreThemedSheet()
            .onAppear { focused = true }
        }
    }

    private func submit(_ word: String) {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        MarketSearchHistory.add(trimmed)
        dismiss()
        onSearch(trimmed)
    }
}

private enum MarketSearchHistory {
    private static let key = "standalone.market.searchHistory"
    static func load() -> [String] {
        UserDefaults.standard.stringArray(forKey: key) ?? []
    }
    static func add(_ word: String) {
        var values = load().filter { $0 != word }
        values.insert(word, at: 0)
        UserDefaults.standard.set(Array(values.prefix(20)), forKey: key)
    }
    static func clear() { UserDefaults.standard.removeObject(forKey: key) }
}

/// 简单流式 chips（历史记录）。
private struct FlowChips: View {
    let words: [String]
    let onTap: (String) -> Void
    var body: some View {
        // 两列网格近似流式排布，避免自写 Layout 的复杂度。
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12),
                            GridItem(.flexible(), spacing: 12)],
                  alignment: .leading, spacing: 10) {
            ForEach(words, id: \.self) { word in
                Button { onTap(word) } label: {
                    Text(word)
                        .font(.system(size: 14))
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
                        .lineLimit(1)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(AmoreThemed.isActive ? AmoreThemed.card.opacity(0.96)
                                        : ChatTheme.surface, in: Capsule())
                        .overlay {
                            if AmoreThemed.isActive {
                                Capsule().strokeBorder(AmoreThemed.dash,
                                                       style: AmoreThemed.strokeStyle(lineWidth: 1.2))
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// 上传表单：人设版按新建人物字段，世界书版封面/名字/简介/标签/条目；
/// 另保留原文件上传入口。提交拼文本文件 + cover/tags/gender/intro 字段。
@MainActor
private struct MarketUploadView: View {
    let client: MarketClient
    let maxBytes: Int64
    let onDone: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(BackendAuthStore.self) private var backend

    @State private var kind: MarketKind = .persona
    @State private var name = ""
    @State private var intro = ""
    @State private var tags: [String] = []
    @State private var tagDraft = ""
    // 人设字段
    @State private var gender = "未知"
    @State private var personaTab = 0 // 0 基础 / 1 对话
    @State private var setting = ""
    @State private var voice = "默认声线"
    @State private var language = "中文"
    @State private var relationToTA = ""
    @State private var taCallsMe = ""
    @State private var style = ""
    @State private var userSetting = ""
    @State private var actionDescription = true
    @State private var maxReplies = 1
    @State private var dialogueSample = ""
    // 世界书字段
    @State private var entries = ""
    // 封面
    @State private var pickedCover: PhotosPickerItem?
    @State private var coverImage: UIImage?
    @State private var coverScale: CGFloat = 1
    @State private var coverOffset: CGSize = .zero
    @State private var lastCoverOffset: CGSize = .zero
    @State private var lastCoverScale: CGFloat = 1
    // 文件入口
    @State private var showingFilePicker = false
    @State private var pickedFile: URL?
    // 状态
    @State private var uploading = false
    @State private var error: String?
    @State private var importNotice: String?

    private var textColor: Color { AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text }
    private var mutedColor: Color { AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted }
    private var accentColor: Color { AmoreThemed.isActive ? AmoreThemed.accentText : ChatTheme.accent }

    var body: some View {
        NavigationStack {
            Form {
                if backend.currentAccessToken == nil {
                    Section {
                        Label("未登录：请先去「设置」登录账号后再上传。", systemImage: "person.crop.circle.badge.exclamationmark")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                    .amoreThemedRow()
                }
                Section {
                    Picker("类型", selection: $kind) {
                        Text("人设").tag(MarketKind.persona)
                        Text("世界书").tag(MarketKind.worldbook)
                        if pickedFile != nil { Text("其他").tag(MarketKind.other) }
                    }
                    .pickerStyle(.segmented)
                }
                .amoreThemedRow()

                Section("封面") { coverPicker }
                    .amoreThemedRow()

                if kind == .persona { personaSections }
                else if kind == .worldbook { worldbookSections }
                else { otherSections }

                Section("简介") {
                    TextField("一句话介绍，会显示在市场卡片上", text: $intro, axis: .vertical)
                        .lineLimit(2...4)
                }
                .amoreThemedRow()

                Section("标签") { tagEditor }
                    .amoreThemedRow()

                Section {
                    if let pickedFile {
                        LabeledContent("已选文件", value: pickedFile.lastPathComponent)
                        Button("移除文件，改用表单内容", role: .destructive) {
                            try? FileManager.default.removeItem(at: pickedFile)
                            self.pickedFile = nil
                            if kind == .other { kind = .persona }
                        }
                    } else {
                        Button { showingFilePicker = true } label: {
                            Label("或从文件导入（txt / md / json / docx / pdf）", systemImage: "folder")
                        }
                    }
                    Text("上限 \(ByteCountFormatter.string(fromByteCount: maxBytes, countStyle: .file))")
                        .font(.footnote).foregroundStyle(mutedColor)
                }
                .amoreThemedRow()

                if let importNotice {
                    Section { Label(importNotice, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green) }
                        .amoreThemedRow()
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                        .amoreThemedRow()
                }
            }
            .navigationTitle("上传到市场")
            .navigationBarTitleDisplayMode(.inline)
            .amoreThemedSheet()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(uploading)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if uploading {
                        ProgressView()
                    } else {
                        Button("上传") { submit() }
                    }
                }
            }
            .sheet(isPresented: $showingFilePicker) {
                AnyDocumentPicker(onPick: { url in
                    showingFilePicker = false
                    pickFile(url)
                }, onCancel: { showingFilePicker = false })
            }
            .onChange(of: pickedCover) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        coverImage = image
                        coverScale = 1
                        coverOffset = .zero
                        lastCoverOffset = .zero
                        lastCoverScale = 1
                    }
                }
            }
        }
    }

    // MARK: - 封面选择 + 3:4 裁剪预览（可拖动缩放，提交按此变换居中裁剪）

    private var coverPicker: some View {
        VStack(spacing: 10) {
            ZStack {
                if let coverImage {
                    Image(uiImage: coverImage)
                        .resizable()
                        .scaledToFill()
                        .scaleEffect(coverScale)
                        .offset(coverOffset)
                } else {
                    LinearGradient(colors: AmoreThemed.palette?.gradient
                                       ?? [ChatTheme.raised, ChatTheme.surface],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    VStack(spacing: 6) {
                        Image(systemName: "photo.badge.plus")
                            .font(.system(size: 30, weight: .light))
                        Text("选择封面（3:4）").font(.footnote)
                    }
                    .foregroundStyle(mutedColor)
                }
            }
            .frame(width: 180, height: 240)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(AmoreThemed.isActive ? AmoreThemed.dash : ChatTheme.line,
                                  style: StrokeStyle(lineWidth: 1.5,
                                                     dash: AmoreThemed.dashPattern))
            }
            .gesture(
                DragGesture()
                    .onChanged { value in
                        coverOffset = CGSize(
                            width: min(120, max(-120, lastCoverOffset.width + value.translation.width)),
                            height: min(160, max(-160, lastCoverOffset.height + value.translation.height)))
                    }
                    .onEnded { _ in lastCoverOffset = coverOffset }
            )
            .simultaneousGesture(
                MagnifyGesture()
                    .onChanged { value in
                        coverScale = min(3, max(1, lastCoverScale * value.magnification))
                    }
                    .onEnded { _ in lastCoverScale = coverScale }
            )
            HStack(spacing: 16) {
                PhotosPicker(selection: $pickedCover, matching: .images) {
                    Label(coverImage == nil ? "选择封面" : "更换封面", systemImage: "photo")
                }
                if coverImage != nil {
                    Button("移除", role: .destructive) {
                        coverImage = nil
                        pickedCover = nil
                    }
                }
            }
            if coverImage != nil {
                Text("拖动 / 双指缩放调整裁剪范围").font(.caption).foregroundStyle(mutedColor)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
    }

    /// 按预览变换把封面渲染成 600×800 JPEG。
    private func coverJPEG() -> Data? {
        guard let coverImage else { return nil }
        let target = CGSize(width: 600, height: 800)
        let base = max(target.width / coverImage.size.width,
                       target.height / coverImage.size.height) * coverScale
        let drawn = CGSize(width: coverImage.size.width * base,
                           height: coverImage.size.height * base)
        // 预览框 180×240 → 目标 600×800，位移按 600/180 放大。
        let factor = target.width / 180
        let origin = CGPoint(x: (target.width - drawn.width) / 2 + coverOffset.width * factor,
                             y: (target.height - drawn.height) / 2 + coverOffset.height * factor)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let rendered = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            coverImage.draw(in: CGRect(origin: origin, size: drawn))
        }
        return rendered.jpegData(compressionQuality: 0.82)
    }

    // MARK: - 人设表单

    @ViewBuilder private var personaSections: some View {
        Section {
            TextField("名字", text: $name)
            Picker("性别", selection: $gender) {
                Text("男").tag("男")
                Text("女").tag("女")
                Text("未知").tag("未知")
            }
            .pickerStyle(.segmented)
            Picker("编辑", selection: $personaTab) {
                Text("基础").tag(0)
                Text("对话").tag(1)
            }
            .pickerStyle(.segmented)
        }
        .amoreThemedRow()

        if personaTab == 0 {
            Section("人物设定") {
                TextEditor(text: $setting).frame(minHeight: 130)
            }
            .amoreThemedRow()
            Section {
                Menu {
                    ForEach(["默认声线", "温柔女声", "清朗男声", "少年音", "御姐音"], id: \.self) { option in
                        Button(option) { voice = option }
                    }
                } label: {
                    HStack {
                        Text("声线选择").foregroundStyle(textColor)
                        Spacer()
                        Text(voice).foregroundStyle(mutedColor)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption).foregroundStyle(mutedColor)
                    }
                }
                Menu {
                    ForEach(["中文", "English", "日本語", "한국어"], id: \.self) { option in
                        Button(option) { language = option }
                    }
                } label: {
                    HStack {
                        Text("交流语言").foregroundStyle(textColor)
                        Spacer()
                        Text(language).foregroundStyle(mutedColor)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption).foregroundStyle(mutedColor)
                    }
                }
                TextField("我是 TA 的（如：朋友 / 恋人 / 主人）", text: $relationToTA)
                TextField("TA 称呼我（如：哥哥 / 主人 / 我的名字）", text: $taCallsMe)
                TextField("表达风格（如：温柔简短 / 毒舌 / 文艺）", text: $style)
            }
            .amoreThemedRow()
            Section("用户设定") {
                TextEditor(text: $userSetting).frame(minHeight: 80)
            }
            .amoreThemedRow()
            Section("进阶选项") {
                Toggle("动作描述", isOn: $actionDescription)
                    .tint(AmoreThemed.isActive ? AmoreThemed.tint : .green)
                Stepper("单次最多回复：\(maxReplies) 条", value: $maxReplies, in: 1...10)
            }
            .amoreThemedRow()
        } else {
            Section("对话示例") {
                TextEditor(text: $dialogueSample).frame(minHeight: 160)
                Text("写几轮你与 TA 的对话示例，帮助 TA 模仿语气。")
                    .font(.footnote).foregroundStyle(mutedColor)
            }
            .amoreThemedRow()
        }
    }

    // MARK: - 世界书 / 其他表单

    @ViewBuilder private var worldbookSections: some View {
        Section {
            TextField("名字", text: $name)
        }
        .amoreThemedRow()
        Section("条目内容") {
            TextEditor(text: $entries).frame(minHeight: 200)
            Text("世界观、地点、势力、规则等条目都可以写在这里。")
                .font(.footnote).foregroundStyle(mutedColor)
        }
        .amoreThemedRow()
    }

    @ViewBuilder private var otherSections: some View {
        Section {
            TextField("名字", text: $name)
        }
        .amoreThemedRow()
    }

    // MARK: - 标签编辑

    private var tagEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !tags.isEmpty {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10),
                                    GridItem(.flexible(), spacing: 10),
                                    GridItem(.flexible(), spacing: 10)],
                          alignment: .leading, spacing: 8) {
                    ForEach(tags, id: \.self) { tag in
                        HStack(spacing: 4) {
                            Text(tag).font(.system(size: 13)).lineLimit(1)
                            Button { tags.removeAll { $0 == tag } } label: {
                                Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("删除标签 \(tag)")
                        }
                        .foregroundStyle(accentColor)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background((AmoreThemed.isActive ? AmoreThemed.primary : ChatTheme.accent)
                            .opacity(0.14), in: Capsule())
                    }
                }
            }
            HStack(spacing: 8) {
                TextField("输入标签后点添加", text: $tagDraft)
                    .submitLabel(.done)
                    .onSubmit { addTag() }
                Button("添加") { addTag() }
                    .disabled(tagDraft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(.vertical, 4)
    }

    private func addTag() {
        let tag = tagDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tag.isEmpty, tags.count < 10, !tags.contains(tag) else { tagDraft = ""; return }
        tags.append(String(tag.prefix(16)))
        tagDraft = ""
    }

    // MARK: - 文件入口与提交

    private func pickFile(_ source: URL) {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let extensionName = source.pathExtension.lowercased()
        let allowed = ["txt", "text", "md", "markdown", "json", "docx", "doc", "pdf"]
        guard allowed.contains(extensionName) else {
            error = "只支持 txt、md、text、json、docx、doc、pdf 文件。"
            return
        }
        do {
            let temp = FileManager.default.temporaryDirectory
                .appendingPathComponent("market-pick-" + UUID().uuidString)
                .appendingPathExtension(extensionName)
            let bytes = try LocalDocumentImport.copy(source, to: temp, maxBytes: Int(maxBytes))
            guard bytes > 0 else { return }
            if let old = pickedFile { try? FileManager.default.removeItem(at: old) }
            pickedFile = temp
            if name.trimmingCharacters(in: .whitespaces).isEmpty {
                name = source.deletingPathExtension().lastPathComponent
            }
            // 自动识别内容填入表单：解析成功后改走表单提交，用户改字段能生效；
            // 解析不了（扫描版 PDF 等）保留原文件直传，不丢文件。
            if let text = Self.readImportText(temp, extensionName: extensionName),
               applyImportedText(text, fileName: source.deletingPathExtension().lastPathComponent) {
                try? FileManager.default.removeItem(at: temp)
                pickedFile = nil
                importNotice = "已识别文件内容并填入表单，检查后点「上传」即可。"
                error = nil
            } else {
                importNotice = "没能识别出可填字段，已保留原文件，填好名字/简介后可直接上传。"
            }
        } catch {
            self.error = error.localizedDescription
        }
    }


    /// 读导入文件文本：txt/md/json 直读，docx 走已有解析，pdf 暂不解析（保留原文件）。
    private static func readImportText(_ url: URL, extensionName: String) -> String? {
        if extensionName == "docx" || extensionName == "doc" {
            return try? OfficeDocumentText.docx(url)
        }
        guard ["txt", "text", "md", "markdown", "json"].contains(extensionName),
              let data = try? Data(contentsOf: url), data.count <= 4_000_000 else { return nil }
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .utf16)
    }

    /// 把导入文本识别填入表单字段。返回是否填到了正文（设定/条目）。
    @discardableResult
    private func applyImportedText(_ raw: String, fileName: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        if let data = text.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) {
            return applyImportedJSON(object, fileName: fileName)
        }
        // 类型识别
        if text.contains("【世界书】") || text.contains("条目内容：") { kind = .worldbook }
        else if text.contains("【人设】") || text.contains("人物设定") { kind = .persona }
        func field(_ labels: [String]) -> String? {
            for label in labels {
                for line in text.components(separatedBy: "\n") {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    if trimmed.hasPrefix(label) {
                        let value = String(trimmed.dropFirst(label.count))
                            .trimmingCharacters(in: CharacterSet(charactersIn: "：: "))
                        if !value.isEmpty { return value }
                    }
                }
            }
            return nil
        }
        func section(_ labels: [String]) -> String? {
            let lines = text.components(separatedBy: "\n")
            for (index, line) in lines.enumerated() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard labels.contains(where: { trimmed == $0 || trimmed == $0 + "：" || trimmed == $0 + ":" })
                else { continue }
                var collected: [String] = []
                for next in lines.dropFirst(index + 1) {
                    let t = next.trimmingCharacters(in: .whitespaces)
                    if ["声线", "交流语言", "我是TA的", "TA称呼我", "表达风格", "用户设定",
                        "动作描述", "单次最多回复", "对话示例", "标签", "简介", "性别"]
                        .contains(where: { t.hasPrefix($0 + "：") || t.hasPrefix($0 + ":") || t == $0 }) {
                        break
                    }
                    collected.append(next)
                }
                let value = collected.joined(separator: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { return value }
            }
            return nil
        }
        if let value = field(["【人设】", "【世界书】", "名字", "名称", "name"]) { name = value }
        else if name.isEmpty { name = fileName }
        if let value = field(["简介", "介绍", "description"]) { intro = value }
        if let value = field(["性别"]) , ["男", "女"].contains(value) { gender = value }
        if let value = field(["表达风格", "风格"]) { style = value }
        if let value = field(["我是TA的", "我是 TA 的"]) { relationToTA = value }
        if let value = field(["TA称呼我", "TA 称呼我"]) { taCallsMe = value }
        if let value = field(["标签"]) {
            tags = value.components(separatedBy: CharacterSet(charactersIn: "、,，/ "))
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                .prefix(10).map { String($0.prefix(16)) }
        }
        if let value = section(["用户设定"]) { userSetting = value }
        if let value = section(["对话示例"]) { dialogueSample = value }
        if kind == .worldbook {
            if let value = section(["条目内容", "条目", "世界书"]) { entries = value; return true }
            entries = text; return true
        }
        if let value = section(["人物设定", "人设设定", "设定"]) { setting = value; return true }
        // 无结构 txt：首行短当名字，其余整段作设定，首段作简介。
        let lines = text.components(separatedBy: "\n")
        if let first = lines.first?.trimmingCharacters(in: .whitespaces),
           first.count <= 30, lines.count > 1 {
            if name == fileName { name = first }
            setting = lines.dropFirst().joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            setting = text
        }
        if intro.isEmpty {
            intro = String(setting.components(separatedBy: "\n\n").first?
                .replacingOccurrences(of: "\n", with: " ").prefix(80) ?? "")
        }
        return !setting.isEmpty
    }

    /// JSON 识别：兼容本 App 导出、SillyTavern 角色卡（data.*）与世界书 entries。
    @discardableResult
    private func applyImportedJSON(_ object: Any, fileName: String) -> Bool {
        func dict(_ value: Any?) -> [String: Any]? { value as? [String: Any] }
        var root = dict(object) ?? [:]
        if let data = dict(root["data"]) { for (k, v) in data where root[k] == nil { root[k] = v } }
        func str(_ keys: [String]) -> String? {
            for key in keys {
                if let value = root[key] as? String {
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { return trimmed }
                }
            }
            return nil
        }
        // 世界书 entries：数组或字典，拼条目正文。
        var entryTexts: [String] = []
        if let list = root["entries"] as? [Any] {
            for item in list {
                if let d = dict(item), let content = d["content"] as? String, !content.isEmpty {
                    let title = (d["comment"] as? String) ?? (d["name"] as? String) ?? ""
                    entryTexts.append(title.isEmpty ? content : "【\(title)】\n\(content)")
                } else if let content = item as? String, !content.isEmpty {
                    entryTexts.append(content)
                }
            }
        } else if let map = dict(root["entries"]) {
            for value in map.values {
                if let d = dict(value), let content = d["content"] as? String, !content.isEmpty {
                    let title = (d["comment"] as? String) ?? ""
                    entryTexts.append(title.isEmpty ? content : "【\(title)】\n\(content)")
                }
            }
        }
        name = str(["name", "title", "char_name"]) ?? fileName
        intro = str(["intro", "description", "summary"]) ?? intro
        if let value = str(["gender"]), ["男", "女"].contains(value) { gender = value }
        style = str(["style", "personality"]) ?? style
        relationToTA = str(["relationToTA", "relation"]) ?? relationToTA
        taCallsMe = str(["taCallsMe"]) ?? taCallsMe
        userSetting = str(["userSetting", "scenario"]) ?? userSetting
        dialogueSample = str(["dialogueSample", "mes_example", "first_mes"]) ?? dialogueSample
        if let list = root["tags"] as? [Any] {
            tags = list.compactMap { $0 as? String }.filter { !$0.isEmpty }
                .prefix(10).map { String($0.prefix(16)) }
        }
        if !entryTexts.isEmpty {
            kind = .worldbook
            entries = entryTexts.joined(separator: "\n\n")
            return true
        }
        kind = .persona
        setting = str(["setting", "persona", "systemPrompt", "system_prompt", "basic",
                       "instruction", "description", "personality"]) ?? ""
        if intro.isEmpty, !setting.isEmpty {
            intro = String(setting.replacingOccurrences(of: "\n", with: " ").prefix(80))
        }
        return !setting.isEmpty
    }

    /// 把表单拼成人设/世界书文本（作为 file part 上传）。
    private func composedText() -> String {
        var lines: [String] = []
        switch kind {
        case .persona:
            lines.append("【人设】\(name)")
            lines.append("性别：\(gender)")
            if !intro.isEmpty { lines.append("简介：\(intro)") }
            lines.append("")
            lines.append("人物设定：")
            lines.append(setting)
            lines.append("")
            lines.append("声线：\(voice)")
            lines.append("交流语言：\(language)")
            if !relationToTA.isEmpty { lines.append("我是TA的：\(relationToTA)") }
            if !taCallsMe.isEmpty { lines.append("TA称呼我：\(taCallsMe)") }
            if !style.isEmpty { lines.append("表达风格：\(style)") }
            if !userSetting.isEmpty {
                lines.append("")
                lines.append("用户设定：")
                lines.append(userSetting)
            }
            lines.append("")
            lines.append("动作描述：\(actionDescription ? "开启" : "关闭")")
            lines.append("单次最多回复：\(maxReplies) 条")
            if !dialogueSample.isEmpty {
                lines.append("")
                lines.append("对话示例：")
                lines.append(dialogueSample)
            }
        case .worldbook:
            lines.append("【世界书】\(name)")
            if !intro.isEmpty { lines.append("简介：\(intro)") }
            lines.append("")
            lines.append("条目内容：")
            lines.append(entries)
        case .other:
            lines.append(name)
            if !intro.isEmpty { lines.append(intro) }
        }
        if !tags.isEmpty {
            lines.append("")
            lines.append("标签：\(tags.joined(separator: "、"))")
        }
        return lines.joined(separator: "\n")
    }

    private func submit() {
        error = nil
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { error = "请填写名字。"; return }
        if pickedFile == nil {
            if kind == .persona && setting.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                error = "请填写人物设定（基础页），或从文件导入。"
                personaTab = 0
                return
            }
            if kind == .worldbook && entries.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                error = "请填写条目内容，或从文件导入。"
                return
            }
        }
        guard let token = backend.currentAccessToken else {
            error = "未登录：请先去「设置」登录账号后再上传。"
            return
        }
        uploading = true
        Task {
            do {
                let file: URL
                var temporary: URL?
                if let pickedFile {
                    file = pickedFile
                } else {
                    let temp = FileManager.default.temporaryDirectory
                        .appendingPathComponent("market-form-" + UUID().uuidString)
                        .appendingPathExtension("txt")
                    try Data(composedText().utf8).write(to: temp)
                    temporary = temp
                    file = temp
                }
                defer { if let temporary { try? FileManager.default.removeItem(at: temporary) } }
                let extras = MarketClient.UploadExtras(
                    coverJPEG: coverJPEG(),
                    tags: tags,
                    gender: kind == .persona ? gender : nil,
                    intro: intro.isEmpty ? nil : intro)
                _ = try await client.upload(file: file, kind: kind, title: trimmedName,
                                            description: intro, token: token, extras: extras)
                if let pickedFile { try? FileManager.default.removeItem(at: pickedFile) }
                uploading = false
                onDone()
            } catch {
                self.error = error.localizedDescription
                uploading = false
            }
        }
    }
}

/// 详情页：封面大图、名字、标签、作者、简介、设定预览、开始聊天/导入。
@MainActor
private struct MarketDetailView: View {
    let item: MarketItem
    @Bindable var controller: ChatController
    let client: MarketClient
    let onDismissAll: () -> Void
    var onOpenChat: (() -> Void)? = nil
    var onDeleted: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(BackendAuthStore.self) private var backend
    @State private var busy = false
    @State private var error: String?
    @State private var notice: String?
    @State private var historyOpen = false
    @State private var preview: String?
    @State private var previewLoading = true
    @State private var confirmingDelete = false
    @State private var importedToLibrary = false

    private var textColor: Color { AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text }
    private var mutedColor: Color { AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted }
    private var accentColor: Color { AmoreThemed.isActive ? AmoreThemed.accentText : ChatTheme.accent }
    private var primaryColor: Color { AmoreThemed.isActive ? AmoreThemed.primary : ChatTheme.accent }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    MarketCoverImage(urlString: item.coverUrl, kind: item.kind)
                        .frame(maxWidth: .infinity)
                        .frame(height: 340)
                        .clipShape(AmoreThemed.cardShape())
                        .overlay {
                            if AmoreThemed.isActive {
                                AmoreThemed.cardShape()
                                    .strokeBorder(AmoreThemed.dash.opacity(0.65),
                                                  style: AmoreThemed.strokeStyle(lineWidth: 1.2))
                                    .allowsHitTesting(false)
                            }
                        }

                    VStack(alignment: .leading, spacing: 8) {
                        Text(item.title)
                            .font(AmoreThemed.titleFont(size: 26, weight: .bold))
                            .tracking(AmoreThemed.titleTracking)
                            .foregroundStyle(textColor)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                chip(item.kind.title)
                                if let gender = item.gender, !gender.isEmpty { chip(gender) }
                                ForEach(item.displayTags, id: \.self) { tag in chip(tag) }
                            }
                        }
                        HStack(spacing: 6) {
                            Image(systemName: "person.crop.circle")
                            Text(item.owner)
                            Text("·")
                            Text(item.createdAt, style: .date)
                            Text("·")
                            Text(ByteCountFormatter.string(fromByteCount: item.sizeBytes,
                                                           countStyle: .file))
                        }
                        .font(.footnote)
                        .foregroundStyle(mutedColor)
                    }

                    if !item.displayIntro.isEmpty {
                        sectionCard("简介") {
                            Text(item.displayIntro).foregroundStyle(textColor)
                        }
                    }

                    sectionCard("设定预览") {
                        if previewLoading {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("正在加载预览…").foregroundStyle(mutedColor)
                            }
                        } else if let preview, !preview.isEmpty {
                            Text(preview)
                                .font(.system(size: 14))
                                .foregroundStyle(textColor)
                                .textSelection(.enabled)
                        } else {
                            Text("暂无可预览的文本，导入后即可查看完整设定。")
                                .foregroundStyle(mutedColor)
                        }
                    }

                    if let error {
                        Text(error).font(.footnote).foregroundStyle(.red)
                    }

                    VStack(spacing: 12) {
                        Button { run { try await importAndChat() } } label: {
                            HStack(spacing: 8) {
                                if busy { ProgressView().tint(.white) }
                                Text(item.kind == .persona ? "导入到人设库并开始聊天"
                                     : item.kind == .worldbook ? "导入到世界书库并开始聊天"
                                     : "导入并开始聊天")
                                    .font(.system(size: 17, weight: .semibold))
                            }
                            .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.onPrimary : .white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(primaryColor, in: Capsule())
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(busy)

                        Menu {
                            if item.kind != .other {
                                Button(item.kind == .persona ? "只导入到人设库" : "只导入到世界书库") {
                                    run { try await importOnly() }
                                }
                            } else {
                                Button("注入当前会话") { run { try await injectCurrent() } }
                                    .disabled(controller.currentID == nil)
                                Button("选择历史会话注入…") { historyOpen = true }
                            }
                            Button("保存到本地") { run { try await saveLocal() } }
                        } label: {
                            Text("导入")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(accentColor)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(AmoreThemed.isActive ? AmoreThemed.card.opacity(0.96)
                                                : ChatTheme.surface, in: Capsule())
                                .overlay {
                                    Capsule().strokeBorder(
                                        AmoreThemed.isActive ? AmoreThemed.dash : ChatTheme.line,
                                        style: StrokeStyle(lineWidth: 1.5,
                                                           dash: AmoreThemed.dashPattern))
                                }
                                .contentShape(Capsule())
                        }
                        .disabled(busy)
                    }
                    .padding(.top, 4)
                    Color.clear.frame(height: 24)
                }
                .padding(18)
            }
            .navigationTitle(item.title)
            .navigationBarTitleDisplayMode(.inline)
            .amoreThemedSheet()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                if backend.currentAccessToken != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button(role: .destructive) { confirmingDelete = true } label: {
                            Image(systemName: "trash")
                        }
                        .accessibilityLabel("删除自己上传的内容")
                    }
                }
            }
            .confirmationDialog("删除这条市场内容？", isPresented: $confirmingDelete,
                                titleVisibility: .visible) {
                Button("删除", role: .destructive) { run { try await deleteOwn() } }
                Button("取消", role: .cancel) {}
            } message: {
                Text("只能删除自己上传的内容，删除后其他人将无法再下载。")
            }
            .sheet(isPresented: $historyOpen) {
                MarketSessionPicker(sessions: controller.sessions) { id in
                    run { try await injectHistory(id) }
                }
            }
            .alert("市场", isPresented: Binding(get: { notice != nil },
                                                set: { if !$0 { notice = nil } })) {
                if importedToLibrary {
                    Button("开始聊天") {
                        controller.newChat(title: String(item.title.prefix(40)))
                        startChat()
                    }
                }
                Button("好", role: .cancel) {}
            } message: { Text(notice ?? "") }
            .task { await loadPreview() }
        }
    }

    private func chip(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(accentColor)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(primaryColor.opacity(0.14), in: Capsule())
            .lineLimit(1)
    }

    @ViewBuilder
    private func sectionCard<Content: View>(_ title: String,
                                            @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(textColor)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(AmoreThemed.isActive ? AmoreThemed.card.opacity(AmoreThemed.isDark ? 0.88 : 0.96)
                        : ChatTheme.surface,
                    in: AmoreThemed.cardShape())
        .overlay {
            if AmoreThemed.isActive {
                AmoreThemed.cardShape()
                    .strokeBorder(AmoreThemed.dash, style: AmoreThemed.strokeStyle(lineWidth: 1.5))
                    .allowsHitTesting(false)
            }
        }
    }

    /// 设定预览：小文件直接下载文本预览，大文件/失败退回 description。
    private func loadPreview() async {
        defer { previewLoading = false }
        guard item.sizeBytes <= 512 * 1024 else {
            preview = item.description.isEmpty ? nil : item.description
            return
        }
        if let text = try? await contextText() {
            preview = String(text.prefix(4000))
        } else {
            preview = item.description.isEmpty ? nil : item.description
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true; error = nil
        Task {
            do { try await work() }
            catch let error as MarketError { self.error = error.localizedDescription }
            catch { self.error = "操作失败，请检查网络后重试。\(error.localizedDescription)" }
            busy = false
        }
    }

    private func download() async throws -> URL {
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("market-" + UUID().uuidString)
            .appendingPathExtension((item.fileName as NSString).pathExtension.lowercased())
        try await client.download(item, to: temp)
        return temp
    }

    private func saveLocal() async throws {
        let file = try await download()
        defer { try? FileManager.default.removeItem(at: file) }
        let base = try ImportFolder.directory().appendingPathComponent("Market", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let extensionName = file.pathExtension
        let stem = item.title.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-").prefix(60)
        var target = base.appendingPathComponent("\(stem).\(extensionName)")
        var n = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = base.appendingPathComponent("\(stem)-\(n).\(extensionName)"); n += 1
        }
        try FileManager.default.copyItem(at: file, to: target)
        notice = "已保存到「文件 → 我的 iPhone → AmoreChat → Imports → Market」。"
    }

    private func contextText() async throws -> String {
        let file = try await download()
        defer { try? FileManager.default.removeItem(at: file) }
        return try MarketDocument.text(at: file)
    }

    private func injectCurrent() async throws {
        let text = try await contextText()
        guard controller.injectMarketContext(text, title: item.title) else {
            throw MarketError.server(controller.errorText ?? "注入失败。")
        }
        notice = "已注入当前会话；后续消息会携带该背景。"
    }

    private func injectHistory(_ id: UUID) async throws {
        let text = try await contextText()
        guard controller.injectMarketContext(text, title: item.title, into: id) else {
            throw MarketError.server(controller.errorText ?? "注入失败。")
        }
        controller.open(id)
        notice = "已注入所选会话。"
    }

    private func rawContextText() async throws -> String {
        let file = try await download()
        defer { try? FileManager.default.removeItem(at: file) }
        return try MarketDocument.rawText(at: file)
    }

    /// 一键导入本地库：人设写进人设卡库并启用，世界书写进世界书库置顶启用；
    /// 同名条目更新而非重复添加。返回中文成功提示；失败抛中文错误。
    private func importToLibrary(rawText: String) throws -> String {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            throw MarketError.server("导入失败：内容为空，无法写入本地库。")
        }
        guard text.utf8.count <= 2_000_000 else {
            throw MarketError.server("导入失败：内容超过 2 MB，无法写入本地库，可先保存到本地。")
        }
        let store = ContextLibraryStore.shared
        var library = store.library
        switch item.kind {
        case .persona:
            var persona = ContextJSON.persona(text) ?? PersonaProfile()
            if persona.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                persona.name = String(item.title.prefix(120))
            }
            if persona.description.isEmpty { persona.description = item.displayIntro }
            if persona.basic.isEmpty && persona.systemPrompt.isEmpty && persona.instruction.isEmpty {
                persona.basic = text
            }
            if let index = library.personas.firstIndex(where: { $0.name == persona.name }) {
                persona.id = library.personas[index].id
                // 同名更新保留本机已设的音色与主动输出，不被导入覆盖丢失。
                persona.voiceId = library.personas[index].voiceId
                persona.voiceName = library.personas[index].voiceName
                persona.proactiveVoice = library.personas[index].proactiveVoice
                persona.proactiveImage = library.personas[index].proactiveImage
                persona.proactiveVoiceFrequency = library.personas[index].proactiveVoiceFrequency
                persona.proactiveImageFrequency = library.personas[index].proactiveImageFrequency
                let old = library.personas[index]
                persona.phoneEntries = old.phoneEntries
                persona.autonomousMode = old.autonomousMode
                persona.autonomousIntervalHours = old.autonomousIntervalHours
                persona.chatAutonomousMode = old.chatAutonomousMode
                persona.chatAutonomousIntervalMinutes = old.chatAutonomousIntervalMinutes
                persona.appLockMode = old.appLockMode
                persona.memoryEnabled = old.memoryEnabled
                persona.recallPast = old.recallPast
                persona.memoryCount = old.memoryCount
                library.personas[index] = persona
            } else {
                library.personas.append(persona)
            }
            library.selectedPersonaID = persona.id
            store.replace(library)
            guard store.library.personas.contains(where: { $0.id == persona.id }),
                  store.library.selectedPersonaID == persona.id else {
                throw MarketError.server("导入失败：人设库写入未生效，请重试。")
            }
            return "已导入到人设库并启用「\(persona.name)」，可在聊天页人设里查看或停用。"
        case .worldbook:
            var book = text.hasPrefix("{")
                ? ContextJSON.worldBook(text, fallback: item.title)
                : WorldBook(name: item.title, description: "", content: text, enabled: true)
            book.description = item.displayIntro
            book.enabled = true
            if book.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw MarketError.server("导入失败：世界书正文为空，无法写入本地库。")
            }
            if let index = library.worldBooks.firstIndex(where: { $0.name == book.name }) {
                book.id = library.worldBooks[index].id
                library.worldBooks.remove(at: index)
            }
            // 置顶便于查找；注入已无条数上限，全部启用世界书都会生效。
            library.worldBooks.insert(book, at: 0)
            store.replace(library)
            guard store.library.worldBooks.first?.id == book.id else {
                throw MarketError.server("导入失败：世界书库写入未生效，请重试。")
            }
            return "已导入到世界书库并启用「\(book.name)」，可在聊天页世界书里查看或停用。"
        case .other:
            throw MarketError.server("该类型暂不能导入到人设/世界书库，可保存到本地或注入会话。")
        }
    }

    private func importOnly() async throws {
        notice = try importToLibrary(rawText: try await rawContextText())
        importedToLibrary = true
    }

    /// 人设/世界书先入库启用再开新会话（发送时由本地库注入，不重复塞 marketPrompt）；
    /// 其他类型保持原注入新会话行为。
    private func importAndChat() async throws {
        guard !controller.isGenerating && !controller.isImporting else {
            throw MarketError.server("请先停止生成或等待导入完成，再开始聊天。")
        }
        if item.kind == .other {
            let text = try await contextText()
            controller.newChat(marketPrompt: "【\(item.title)】\n\(text)",
                               title: String(item.title.prefix(40)))
        } else {
            _ = try importToLibrary(rawText: try await rawContextText())
            controller.newChat(title: String(item.title.prefix(40)))
        }
        startChat()
    }

    private func startChat() {
        // tab 内嵌时切回会话页；sheet 时关闭市场。
        if let onOpenChat { dismiss(); onOpenChat() } else { onDismissAll() }
    }

    private func deleteOwn() async throws {
        guard let token = backend.currentAccessToken else { throw MarketError.unauthorized }
        try await client.delete(item, token: token)
        dismiss()
        onDeleted?()
        // sheet 入口一并关闭市场；tab 内嵌只刷新列表。
        if onOpenChat == nil { onDismissAll() }
    }
}

private struct MarketSessionPicker: View {
    let sessions: [ChatSession]
    let pick: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(sessions) { session in
                Button {
                    dismiss(); pick(session.id)
                } label: {
                    VStack(alignment: .leading) {
                        Text(session.title).lineLimit(1)
                        Text(session.updatedAt, style: .date).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("选择会话")
            .navigationBarTitleDisplayMode(.inline)
            .amoreThemedSheet()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
}
