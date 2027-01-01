import SwiftUI
import UIKit
import Combine

/// 「小手机」页：锁屏大时钟 + 「我的小手机 / TA的小手机」切换，上滑或轻点解锁；
/// 解锁后是玻璃桌面（壁纸 + 时钟/像素小人小组件 + 玻璃图标网格，无底部 dock）。
/// 每个图标都能打开进对应页面（内置日记/待办/任务/钱包/收藏/小号分身/人设广场/
/// 番茄钟/记忆墙/营养小票/音乐/专属空间，及 AI 生成的假微信/天气/日期/笔记等），
/// 页面有本地数据与可交互内容，并带返回按钮。「让AI改」入口生成新假 app 上桌面。
@MainActor
struct PhoneSpaceView: View {
    /// 无人设时「去选人设」：由 Root 打开人设页。
    var onOpenPersona: () -> Void = {}

    private enum Owner: String, CaseIterable {
        case mine, ta
        var title: String { self == .mine ? "我的小手机" : "TA的小手机" }
        var symbol: String { self == .mine ? "iphone" : "person.crop.circle" }
    }

    /// 内置 app（桌面图标），每个都对应一个真实页面。
    enum BuiltinKind: String, CaseIterable, Identifiable {
        case diary, todo, tasks, wallet, favorites, clones, plaza
        case pomodoro, memory, nutrition, music, space, taDiary, peachFarm
        var id: String { rawValue }
        var title: String {
            switch self {
            case .diary: return "日记"
            case .todo: return "待办"
            case .tasks: return "任务"
            case .wallet: return "钱包"
            case .favorites: return "收藏"
            case .clones: return "小号分身"
            case .plaza: return "人设广场"
            case .pomodoro: return "番茄钟"
            case .memory: return "记忆墙"
            case .nutrition: return "营养小票"
            case .music: return "音乐"
            case .space: return "专属空间"
            case .taDiary: return "TA的日记"
            case .peachFarm: return "蜜桃农场"
            }
        }
        var symbol: String {
            switch self {
            case .diary: return "book.closed.fill"
            case .todo: return "checklist"
            case .tasks: return "flag.fill"
            case .wallet: return "wallet.pass.fill"
            case .favorites: return "heart.fill"
            case .clones: return "person.2.fill"
            case .plaza: return "person.3.fill"
            case .pomodoro: return "timer"
            case .memory: return "photo.on.rectangle.angled"
            case .nutrition: return "receipt.fill"
            case .music: return "music.note"
            case .space: return "sparkles"
            case .taDiary: return "heart.text.square.fill"
            case .peachFarm: return "leaf.fill"
            }
        }
    }

    /// 桌面打开的目标页（内置 app 或 AI 假 app）。
    enum Destination: Identifiable, Equatable {
        case builtin(BuiltinKind)
        case aiApp(UUID)
        var id: String {
            switch self {
            case .builtin(let kind): return "builtin.\(kind.rawValue)"
            case .aiApp(let id): return "ai.\(id.uuidString)"
            }
        }
    }

    @Environment(ChatController.self) private var controller
    @State private var store = PhoneSpaceStore.shared
    @State private var local = MiniPhoneLocalStore.shared
    @State private var aiApps = MiniPhoneAppStore.shared
    @State private var libraryStore = ContextLibraryStore.shared
    @State private var owner: Owner = .mine
    @State private var unlocked = false
    @State private var dragOffset: CGFloat = 0
    @State private var destination: Destination?
    @State private var aiSheetOpen = false
    @State private var notice: String?
    @State private var editingDiary: PhoneDiaryEntry?
    @State private var creatingDiary = false
    @State private var editingTodo: PhoneTodoItem?
    @State private var taConsentAsking = false
    @State private var taConsentLoading = false
    @State private var consentedPersonaID: UUID?
    @State private var unlockedPersonaID: UUID?
    @State private var newTodoTitle = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var persona: PersonaProfile? { libraryStore.library.selectedPersona }
    private var personaName: String {
        let name = persona?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "TA" : name
    }

    var body: some View {
        ZStack {
            background
            if unlocked {
                unlockedContent
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                lockContent
                    .offset(y: dragOffset)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            VStack(spacing: 0) {
                ownerSwitcher
                    .padding(.top, 10)
                Spacer(minLength: 0)
            }
        }
        .fullScreenCover(item: $destination) { target in
            destinationPage(target)
        }
        .sheet(isPresented: $aiSheetOpen) {
            AIMiniPhoneSheet(controller: controller) { count in
                notice = "已在小手机桌面新增 \(count) 个 app，长按图标可删除。"
            }
            .amoreThemedSheet()
        }
        .alert("小手机", isPresented: Binding(
            get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("好") { notice = nil }
        } message: {
            Text(notice ?? "")
        }
        .onChange(of: libraryStore.library.selectedPersonaID) { _, id in
            // 同意只绑那个人设：切人设立即锁 TA 小手机并关已打开页。
            if owner == .ta && id != consentedPersonaID {
                owner = .mine; unlocked = false; unlockedPersonaID = nil
                consentedPersonaID = nil; destination = nil
            }
        }
        .alert("打开 \(personaName) 的小手机？", isPresented: $taConsentAsking) {
            Button("向 TA 申请") { requestTAConsent() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("要先经 \(personaName) 同意才能看 TA 的小手机。TA 会按自己的性格和你们的关系决定同意还是拒绝。")
        }
        .overlay {
            if taConsentLoading {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在问 \(personaName)…").font(.system(size: 14, weight: .medium))
                }
                .padding(20)
                .amoreGlass(radius: 20)
            }
        }
    }

    // MARK: - 背景壁纸与主题色

    @ViewBuilder private var background: some View {
        ZStack {
            if AmoreThemed.isActive {
                AmoreThemedBackground().ignoresSafeArea()
            } else {
                LinearGradient(colors: [ChatTheme.canvas, ChatTheme.accentWash.opacity(0.55)],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
            }
            // 壁纸主图：主题主图半透明铺在右上，玻璃图标下透出。
            if let hero = AmoreThemed.heroImage {
                Image(hero)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 260)
                    .opacity(0.38)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .offset(x: 46, y: 54)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private var textColor: Color { AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text }
    private var mutedColor: Color { AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted }
    private var primaryColor: Color { AmoreThemed.isActive ? AmoreThemed.primary : ChatTheme.accent }
    private var onPrimaryColor: Color { AmoreThemed.isActive ? AmoreThemed.onPrimary : .white }
    private var dashColor: Color { AmoreThemed.isActive ? AmoreThemed.dash : ChatTheme.line }

    private var isDeepSeekTheme: Bool { ThemeManager.shared.activeCategory == "amore-deepseek" }

    private func iconTint(_ index: Int) -> Color {
        // DeepSeek 纯黑：iconCycle 是图标底色（#232946），前景必须白/亮蓝，
        // 否则深灰底深蓝图标看不清。
        if isDeepSeekTheme {
            let bright: [Color] = [.white, Color(red: 0xA8 / 255, green: 0xBC / 255, blue: 0xFF / 255)]
            return bright[abs(index) % bright.count]
        }
        let cycle = AmoreThemed.isActive ? AmoreThemed.iconCycle : [ChatTheme.accent]
        return cycle[abs(index) % cycle.count]
    }

    // MARK: - 顶部切换胶囊（玻璃）

    private var ownerSwitcher: some View {
        HStack(spacing: 3) {
            ForEach(Owner.allCases, id: \.self) { item in
                let selected = owner == item
                Button { switchOwner(item) } label: {
                    HStack(spacing: 5) {
                        if selected {
                            Image(systemName: "checkmark")
                                .font(.system(size: 11, weight: .bold))
                                .accessibilityHidden(true)
                        }
                        Image(systemName: item.symbol)
                            .font(.system(size: 13, weight: .semibold))
                            .accessibilityHidden(true)
                        Text(item.title)
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .foregroundStyle(selected ? onPrimaryColor : mutedColor)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 38)
                    .background(selected ? primaryColor.opacity(0.92) : Color.clear,
                                in: Capsule(style: .continuous))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.title)
                .accessibilityIdentifier("phone.owner.\(item.rawValue)")
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .padding(3)
        .amoreGlass(radius: 999, tint: primaryColor)
    }

    private func switchOwner(_ item: Owner) {
        guard item != owner else { return }
        // 打开 TA 的小手机也要 TA 同意：先弹窗申请，同意才切过去，拒绝不给看。
        if item == .ta {
            guard persona != nil else {
                notice = "还没有选人设，先选一个人设再打开 TA 的小手机。"
                return
            }
            taConsentAsking = true
            return
        }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
            owner = item
            unlocked = false
            unlockedPersonaID = nil
            consentedPersonaID = nil
            dragOffset = 0
        }
    }

    /// 真调当前模型，以人设身份判断同意/拒绝（性格+关系），只认明确结论。
    private func requestTAConsent() {
        guard let persona, !taConsentLoading else { return }
        let askedID = persona.id
        taConsentLoading = true
        Task { @MainActor in
            defer { taConsentLoading = false }
            do {
                let reply = try await controller.structuredReply(
                    systemPrompt: AICustomize.personaSystemPrompt(
                        extra: """
                        【事实】你在 AmoreChat 里确实有自己的小手机，里面有你的日记、动态、仿微信、笔记等内容，                        主人现在申请打开看你的小手机。禁止回答「我没有小手机」「不存在需要同意的理由」之类否认小手机存在的话，                        也不要跳出人设谈系统/模型。你按自己的性格、隐私感和与主人的关系真心决定同意还是拒绝，不要无条件同意，                        也可以嘴硬、害羞、提条件，但结论必须明确。
                        输出格式严格两部分：第一行只写「同意」或「拒绝」；第二行起用你自己的口吻第一人称说理由（1-3句，像真人说话）。
                        """,
                        query: "打开小手机申请", sessions: controller.sessions,
                        currentSessionID: controller.currentID),
                    userPrompt: "主人申请打开你的小手机，你同意吗？第一行只写同意或拒绝，第二行起说你的真实理由。",
                    maxTokens: 400)
                let raw = reply.trimmingCharacters(in: .whitespacesAndNewlines)
                // 申请期间切了人设，同意不算数。
                guard libraryStore.library.selectedPersonaID == askedID else {
                    notice = "人设已切换，刚才的回复不算数，请重新申请。"
                    return
                }
                // 容错判定：认首行/全文明确结论，「不同意/不答应」算拒绝；
                // 展示 AI 原话全文，不用模板话术冒充 TA 的回答。
                let firstLine = raw.components(separatedBy: .newlines).first ?? ""
                let refused = raw.contains("不同意") || raw.contains("不答应")
                    || firstLine.contains("拒绝") || firstLine.contains("不给看")
                let agreed = !refused && (firstLine.contains("同意") || firstLine.contains("答应")
                    || firstLine.contains("可以看") || firstLine.contains("给你看"))
                if agreed {
                    consentedPersonaID = askedID
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                        owner = .ta
                        unlocked = false
                        dragOffset = 0
                    }
                    notice = "\(personaName)：\(raw)"
                } else if refused {
                    notice = "\(personaName)：\(raw)"
                } else {
                    notice = "\(personaName)：\(raw.isEmpty ? "（没有回复）" : raw)\n（没听清 TA 同意还是拒绝，先不打开，再申请一次试试。）"
                }
            } catch {
                notice = "问 \(personaName) 失败（\(error.localizedDescription)），没有得到同意，先不打开 TA 的小手机。"
            }
        }
    }

    // MARK: - 锁屏

    private var lockContent: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 64)
            TimelineView(.everyMinute) { context in
                VStack(spacing: 4) {
                    Text(Self.dateText(context.date))
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(mutedColor)
                    Text(Self.timeText(context.date))
                        .font(.system(size: 82, weight: .semibold, design: .rounded))
                        .foregroundStyle(textColor)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .accessibilityIdentifier("phone.lock.clock")

            lockHero
                .padding(.top, 18)

            Text(owner == .mine ? "我的小手机" : "\(personaName)的小手机")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(textColor)
                .padding(.top, 10)
            if owner == .ta, persona == nil {
                Text("还没有选人设，解锁后去选一个吧")
                    .font(.system(size: 13))
                    .foregroundStyle(mutedColor)
                    .padding(.top, 4)
            }

            Button { unlock() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 13, weight: .semibold))
                        .accessibilityHidden(true)
                    Text(owner == .mine ? "我的专属空间" : "\(personaName)的专属空间")
                        .font(.system(size: 14, weight: .semibold))
                }
                .foregroundStyle(onPrimaryColor)
                .padding(.horizontal, 18)
                .frame(minHeight: 40)
                .background(primaryColor, in: Capsule(style: .continuous))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 22)
            .accessibilityIdentifier("phone.lock.space")

            Spacer(minLength: 24)

            VStack(spacing: 7) {
                Image(systemName: "chevron.up")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(mutedColor)
                    .accessibilityHidden(true)
                Text("上滑或轻点解锁")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(mutedColor)
                Capsule(style: .continuous)
                    .fill(mutedColor.opacity(0.55))
                    .frame(width: 134, height: 5)
                    .padding(.top, 8)
                    .accessibilityHidden(true)
            }
            .padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { unlock() }
        .gesture(
            DragGesture(minimumDistance: 12)
                .onChanged { value in
                    dragOffset = min(0, value.translation.height)
                }
                .onEnded { value in
                    if value.translation.height < -60
                        || value.predictedEndTranslation.height < -140 {
                        unlock()
                    } else {
                        withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.8)) {
                            dragOffset = 0
                        }
                    }
                }
        )
        .accessibilityIdentifier("phone.lock")
    }

    @ViewBuilder private var lockHero: some View {
        if AmorePink.isActive {
            AmoreSticker(name: "amore_cat_input", width: 92, maxHeight: 84).equatable()
        } else if AmoreYujie.isActive {
            AmoreSticker(name: "yujie_cat", width: 64, maxHeight: 96).equatable()
        } else if let hero = AmoreThemed.heroImage {
            AmoreSticker(name: hero, width: 92, maxHeight: 96).equatable()
        } else {
            PixelCompanionFigure(height: 84)
        }
    }

    private func unlock() {
        guard !unlocked else { return }
        if owner == .ta {
            guard let persona, consentedPersonaID == persona.id else {
                notice = "还没得到 \(personaName) 同意，先申请再打开 TA 的小手机。"
                taConsentAsking = true
                return
            }
            unlockedPersonaID = persona.id
        }
        withAnimation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.86)) {
            unlocked = true
            dragOffset = 0
        }
    }

    private func lock() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) {
            unlocked = false
            unlockedPersonaID = nil
            dragOffset = 0
        }
    }

    // 时钟每秒走字，formatter 静态复用不每秒新建。
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 EEEE"
        return formatter
    }()
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
    private static let entryDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter
    }()

    static func dateText(_ date: Date) -> String { dateFormatter.string(from: date) }
    static func timeText(_ date: Date) -> String { timeFormatter.string(from: date) }
    static func entryDateText(_ date: Date) -> String { entryDateFormatter.string(from: date) }

    // MARK: - 解锁后玻璃桌面

    private var mineKinds: [BuiltinKind] {
        [.diary, .todo, .tasks, .wallet, .favorites, .clones, .plaza,
         .pomodoro, .memory, .nutrition, .music, .space, .peachFarm]
    }
    private var taKinds: [BuiltinKind] {
        [.taDiary, .plaza, .memory, .music, .favorites, .pomodoro]
    }
    private var gridAIApps: [MiniPhoneApp] {
        // dock 已去掉：原 dock 布局的 AI app 并入桌面网格，不丢图标。
        aiApps.apps.filter { $0.layout == "grid" || $0.layout == "dock" }
    }
    private var widgetAIApps: [MiniPhoneApp] {
        aiApps.apps.filter { $0.layout == "widget" }
    }

    private var unlockedContent: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    desktopHeader
                    clockWidget
                    if owner == .mine {
                        ForEach(widgetAIApps) { app in
                            aiWidgetCard(app)
                        }
                    }
                    iconGrid
                    Text(owner == .mine
                         ? "点图标打开对应页面；长按 AI 生成的图标可删除。点「让AI改」可往桌面加新 app。"
                         : "这是 \(personaName) 的小手机桌面，点图标看看 TA 的日记和动态。")
                        .font(.system(size: 12))
                        .foregroundStyle(mutedColor)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 2)
                }
                .padding(.horizontal, 18)
                .padding(.top, 64)
                .padding(.bottom, 24)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .accessibilityIdentifier("phone.unlocked")
    }

    private var desktopHeader: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(owner == .mine ? "我的小手机" : "\(personaName)的小手机")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(textColor)
                Text(owner == .mine ? "玻璃桌面 · 日记、任务和 AI 假 app 都在这里"
                                     : "TA 的日记和动态，本地生成存在人设配置里")
                    .font(.system(size: 13))
                    .foregroundStyle(mutedColor)
            }
            Spacer(minLength: 0)
            if owner == .mine {
                Button { aiSheetOpen = true } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "wand.and.stars")
                            .font(.system(size: 13, weight: .semibold))
                            .accessibilityHidden(true)
                        Text("让AI改")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .foregroundStyle(textColor)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 40)
                    .amoreGlass(radius: 999, tint: primaryColor, thin: true)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("phone.ai.edit")
            }
            Button { lock() } label: {
                Image(systemName: "lock.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(mutedColor)
                    .frame(width: 40, height: 40)
                    .amoreGlass(radius: 999, tint: primaryColor, thin: true)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("锁屏")
            .accessibilityIdentifier("phone.lockButton")
        }
    }

    /// 时钟小组件 + 像素小人小组件（连戳三下互动，与输入栏挂件同一套触发）。
    private var clockWidget: some View {
        HStack(spacing: 14) {
            TimelineView(.everyMinute) { context in
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.timeText(context.date))
                        .font(.system(size: 40, weight: .semibold, design: .rounded))
                        .foregroundStyle(textColor)
                        .monospacedDigit()
                    Text(Self.dateText(context.date))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(mutedColor)
                    Text(owner == .mine ? "我的小手机" : "\(personaName)的小手机")
                        .font(.system(size: 12))
                        .foregroundStyle(mutedColor)
                }
            }
            Spacer(minLength: 0)
            DesktopPixelWidget(controller: controller)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .amoreGlass(radius: 26, tint: primaryColor)
        .accessibilityIdentifier("phone.desktop.clockWidget")
    }

    private func aiWidgetCard(_ app: MiniPhoneApp) -> some View {
        Button { destination = .aiApp(app.id) } label: {
            HStack(spacing: 12) {
                Image(systemName: app.icon)
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(iconTint(app.name.count))
                    .frame(width: 52, height: 52)
                    .amoreGlass(radius: 16, tint: iconTint(app.name.count), thin: true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.name)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(textColor)
                    Text(widgetSummary(app))
                        .font(.system(size: 13))
                        .foregroundStyle(mutedColor)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(mutedColor)
                    .accessibilityHidden(true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .amoreGlass(radius: 24, tint: primaryColor)
            .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(role: .destructive) { aiApps.remove(app.id) } label: {
                Label("删除这个 app", systemImage: "trash")
            }
        }
        .accessibilityIdentifier("phone.desktop.aiWidget.\(app.type)")
    }

    private func widgetSummary(_ app: MiniPhoneApp) -> String {
        let content = app.content
        switch app.type {
        case "weather":
            return [content.city, content.temperature, content.condition]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        case "date":
            return content.dateText ?? Self.dateText(.now)
        default:
            return content.body ?? content.items?.first ?? "点开看看"
        }
    }

    // MARK: - 图标网格

    private var iconGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 4),
                  spacing: 18) {
            let kinds = owner == .mine ? mineKinds : taKinds
            ForEach(Array(kinds.enumerated()), id: \.element.id) { index, kind in
                desktopIcon(title: kind.title, symbol: kind.symbol,
                            tint: iconTint(index), badge: badge(for: kind)) {
                    destination = .builtin(kind)
                }
                .accessibilityIdentifier("phone.desktop.icon.\(kind.rawValue)")
            }
            if owner == .mine {
                ForEach(Array(gridAIApps.enumerated()), id: \.element.id) { index, app in
                    desktopIcon(title: app.name, symbol: app.icon,
                                tint: iconTint(index + 3), badge: nil) {
                        destination = .aiApp(app.id)
                    }
                    .contextMenu {
                        Button { destination = .aiApp(app.id) } label: {
                            Label("打开", systemImage: "arrow.up.forward.app")
                        }
                        Button(role: .destructive) { aiApps.remove(app.id) } label: {
                            Label("删除这个 app", systemImage: "trash")
                        }
                    }
                    .accessibilityIdentifier("phone.desktop.aiIcon.\(app.type)")
                }
                desktopIcon(title: "让AI改", symbol: "wand.and.stars",
                            tint: primaryColor, badge: nil) {
                    aiSheetOpen = true
                }
                .accessibilityIdentifier("phone.desktop.icon.aiEdit")
            }
        }
    }

    private func badge(for kind: BuiltinKind) -> Int? {
        switch kind {
        case .todo:
            let count = store.data.todos.filter { !$0.done }.count
            return count > 0 ? count : nil
        case .tasks:
            let count = local.data.tasks.filter { !$0.done }.count
            return count > 0 ? count : nil
        default:
            return nil
        }
    }

    private func desktopIcon(title: String, symbol: String, tint: Color,
                             badge: Int?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: symbol)
                        .font(.system(size: 27, weight: .medium))
                        .foregroundStyle(tint)
                        .frame(width: 62, height: 62)
                        .background(isDeepSeekTheme
                                    ? Color(red: 0x23 / 255, green: 0x29 / 255, blue: 0x46 / 255)
                                    : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 19, style: .continuous))
                        .amoreGlass(radius: 19,
                                    tint: isDeepSeekTheme
                                        ? Color(red: 0x4D / 255, green: 0x6B / 255, blue: 0xFE / 255)
                                        : tint,
                                    thin: true)
                    if let badge {
                        Text("\(badge)")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .frame(minWidth: 20, minHeight: 20)
                            .background(ChatTheme.danger, in: Capsule())
                            .offset(x: 7, y: -7)
                            .accessibilityHidden(true)
                    }
                }
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(textColor)
                    .shadow(color: AmoreThemed.isDark ? .black.opacity(0.5) : .white.opacity(0.7),
                            radius: 2, y: 1)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    // MARK: - 图标打开的页面（统一返回按钮）

    private func isWeChat(_ target: Destination) -> Bool {
        if case .aiApp(let id) = target {
            return aiApps.apps.first { $0.id == id }?.type == "wechat"
        }
        return false
    }

    private func destinationTitle(_ target: Destination) -> String {
        switch target {
        case .builtin(let kind):
            return kind == .taDiary ? "\(personaName)的日记 / 动态" : kind.title
        case .aiApp(let id):
            return aiApps.apps.first { $0.id == id }?.name ?? "小手机 app"
        }
    }

    @ViewBuilder
    private func destinationPage(_ target: Destination) -> some View {
        if target == .builtin(.peachFarm) {
            // 蜜桃农场全屏游戏页：不套导航栏/滚动容器，退出回小手机桌面。
            PeachFarmView(controller: controller, onExit: { destination = nil })
        } else {
        NavigationStack {
            ZStack {
                background
                // 全屏全面屏：内容铺满整屏，不再套卡片留边；微信页自带滚动+底栏固定。
                if isWeChat(target) {
                    destinationContent(target)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        destinationContent(target)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .scrollDismissesKeyboard(.interactively)
                }
            }
            .navigationTitle(destinationTitle(target))
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(true)
            .toolbar(isWeChat(target) ? .hidden : .automatic, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { destination = nil } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 14, weight: .semibold))
                                .accessibilityHidden(true)
                            Text("返回")
                                .font(.system(size: 15, weight: .medium))
                        }
                    }
                    .accessibilityIdentifier("phone.page.back")
                }
            }
        }
        .amoreThemedSheet()
        .sheet(item: $editingDiary) { entry in
            PhoneDiaryEditor(initial: entry, isNew: false) { saved in
                store.upsertDiary(saved)
                editingDiary = nil
            } onDelete: {
                store.deleteDiary(entry.id)
                editingDiary = nil
            }
            .amoreThemedSheet()
        }
        .sheet(isPresented: $creatingDiary) {
            PhoneDiaryEditor(initial: PhoneDiaryEntry(), isNew: true) { saved in
                store.upsertDiary(saved)
                creatingDiary = false
            } onDelete: { creatingDiary = false }
            .amoreThemedSheet()
        }
        .sheet(item: $editingTodo) { todo in
            PhoneTodoEditor(initial: todo) { title in
                store.renameTodo(todo.id, title: title)
                editingTodo = nil
            } onDelete: {
                store.deleteTodo(todo.id)
                editingTodo = nil
            }
            .amoreThemedSheet()
        }
        }
    }

    @ViewBuilder
    private func destinationContent(_ target: Destination) -> some View {
        switch target {
        case .builtin(.diary):
            myDiaryCard
        case .builtin(.todo):
            myTodoCard
        case .builtin(.space):
            mySpaceCard
        case .builtin(.taDiary):
            taContent
        case .builtin(.tasks):
            MiniPhoneTasksPage()
        case .builtin(.wallet):
            MiniPhoneWalletPage()
        case .builtin(.favorites):
            MiniPhoneFavoritesPage()
        case .builtin(.clones):
            MiniPhoneClonesPage()
        case .builtin(.plaza):
            MiniPhonePlazaPage(onOpenPersona: {
                destination = nil
                onOpenPersona()
            })
        case .builtin(.pomodoro):
            MiniPhonePomodoroPage()
        case .builtin(.memory):
            MiniPhoneMemoryPage()
        case .builtin(.nutrition):
            MiniPhoneNutritionPage()
        case .builtin(.music):
            MiniPhoneMusicPage(songs: MiniPhoneMusicPage.defaultSongs)
        case .builtin(.peachFarm):
            PeachFarmView(controller: controller, onExit: { destination = nil })
        case .aiApp(let id):
            if let app = aiApps.apps.first(where: { $0.id == id }) {
                MiniPhoneAIAppPage(app: app, controller: controller,
                                   personaName: personaName,
                                   onExit: { destination = nil })
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    cardHeader(title: "这个 app 已被删除", symbol: "trash")
                    emptyText("它已经不在小手机桌面上了，返回桌面点「让AI改」可以重新生成。")
                }
                .phoneCard()
            }
        }
    }

    private func cardHeader(title: String, symbol: String,
                            actionTitle: String? = nil,
                            actionSymbol: String = "plus",
                            action: (() -> Void)? = nil) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(primaryColor)
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(textColor)
            Spacer(minLength: 0)
            if let actionTitle, let action {
                Button(action: action) {
                    HStack(spacing: 4) {
                        Image(systemName: actionSymbol)
                            .font(.system(size: 12, weight: .bold))
                            .accessibilityHidden(true)
                        Text(actionTitle)
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(onPrimaryColor)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 32)
                    .background(primaryColor, in: Capsule(style: .continuous))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func emptyText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 14))
            .foregroundStyle(mutedColor)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
    }

    // MARK: - 我的日记

    private var myDiaryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            cardHeader(title: "我的日记", symbol: "book.closed.fill",
                       actionTitle: "写日记") { creatingDiary = true }
            if store.data.diary.isEmpty {
                emptyText("还没有日记，点「写日记」记下今天的第一条吧。")
            } else {
                ForEach(store.data.diary) { entry in
                    Button { editingDiary = entry } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(entry.title.isEmpty ? "无标题" : entry.title)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(textColor)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                                Text(Self.entryDateText(entry.updatedAt))
                                    .font(.system(size: 12))
                                    .foregroundStyle(mutedColor)
                            }
                            if !entry.body.isEmpty {
                                Text(entry.body)
                                    .font(.system(size: 14))
                                    .foregroundStyle(mutedColor)
                                    .lineLimit(3)
                                    .multilineTextAlignment(.leading)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("phone.diary.entry")
                    if entry.id != store.data.diary.last?.id {
                        Divider().overlay(dashColor.opacity(0.45))
                    }
                }
            }
        }
        .phoneCard()
    }

    // MARK: - 待办

    private var myTodoCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            cardHeader(title: "待办", symbol: "checklist")
            HStack(spacing: 8) {
                TextField("新增待办…", text: $newTodoTitle)
                    .font(.system(size: 15))
                    .foregroundStyle(textColor)
                    .submitLabel(.done)
                    .onSubmit { addTodo() }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 40)
                    .amoreGlass(radius: 12, tint: primaryColor, thin: true, shadowRadius: 3)
                    .accessibilityIdentifier("phone.todo.input")
                Button { addTodo() } label: {
                    Text("添加")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(onPrimaryColor)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 40)
                        .background(primaryColor, in: Capsule(style: .continuous))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(newTodoTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity(newTodoTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1)
                .accessibilityIdentifier("phone.todo.add")
            }
            if store.data.todos.isEmpty {
                emptyText("没有待办，想到什么先记在这里。")
            } else {
                ForEach(store.data.todos) { todo in
                    HStack(spacing: 10) {
                        Button { store.toggleTodo(todo.id) } label: {
                            Image(systemName: todo.done ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 21))
                                .foregroundStyle(todo.done ? primaryColor : mutedColor)
                                .frame(width: 32, height: 36)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(todo.done ? "标为未完成" : "标为完成")
                        Button { editingTodo = todo } label: {
                            Text(todo.title)
                                .font(.system(size: 15))
                                .foregroundStyle(todo.done ? mutedColor : textColor)
                                .strikethrough(todo.done)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("phone.todo.entry")
                        Button { store.deleteTodo(todo.id) } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 14))
                                .foregroundStyle(mutedColor)
                                .frame(width: 32, height: 36)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("删除待办")
                    }
                }
            }
        }
        .phoneCard()
    }

    private func addTodo() {
        store.addTodo(newTodoTitle)
        newTodoTitle = ""
    }

    // MARK: - 专属空间

    private var mySpaceCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            cardHeader(title: "我的专属空间", symbol: "sparkles")
            ZStack(alignment: .topLeading) {
                TextEditor(text: Binding(
                    get: { store.data.spaceNote },
                    set: { store.data.spaceNote = $0 }))
                    .font(.system(size: 15))
                    .foregroundStyle(textColor)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 140)
                    .padding(8)
                    .accessibilityIdentifier("phone.space.note")
                if store.data.spaceNote.isEmpty {
                    Text("这里只属于你：写点想法、收藏一句话，或者给自己留个小秘密…")
                        .font(.system(size: 15))
                        .foregroundStyle(mutedColor.opacity(0.75))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 16)
                        .allowsHitTesting(false)
                }
            }
            .amoreGlass(radius: 14, tint: primaryColor, thin: true, shadowRadius: 3)
            Text("输入即保存在本机，不上传。")
                .font(.system(size: 12))
                .foregroundStyle(mutedColor)
        }
        .phoneCard()
    }

    // MARK: - TA的小手机日记

    @ViewBuilder private var taContent: some View {
        if let persona {
            VStack(alignment: .leading, spacing: 12) {
                cardHeader(title: "\(personaName)的日记 / 动态", symbol: "heart.text.square.fill",
                           actionTitle: "刷新生成一条", actionSymbol: "arrow.clockwise") {
                    generateTaEntry(persona: persona)
                }
                let entries = persona.phoneEntries ?? []
                if entries.isEmpty {
                    emptyText("\(personaName)还没有写日记，点「刷新生成一条」让 TA 写第一条吧。")
                } else {
                    ForEach(entries) { entry in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 8) {
                                Text(entry.kindTitle)
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(onPrimaryColor)
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(primaryColor, in: Capsule(style: .continuous))
                                Text(entry.title)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(textColor)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                                Text(Self.entryDateText(entry.createdAt))
                                    .font(.system(size: 12))
                                    .foregroundStyle(mutedColor)
                                Button { deleteTaEntry(persona: persona, entryID: entry.id) } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 13))
                                        .foregroundStyle(mutedColor)
                                        .frame(width: 30, height: 32)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("删除这条")
                            }
                            Text(entry.body)
                                .font(.system(size: 14))
                                .foregroundStyle(mutedColor)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .accessibilityIdentifier("phone.ta.entry")
                        if entry.id != entries.last?.id {
                            Divider().overlay(dashColor.opacity(0.45))
                        }
                    }
                }
            }
            .phoneCard()
        } else {
            VStack(alignment: .leading, spacing: 12) {
                cardHeader(title: "TA的小手机", symbol: "person.crop.circle")
                emptyText("还没有选人设。选好人设后，这里会显示 TA 的日记和动态。")
                Button {
                    destination = nil
                    onOpenPersona()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "person.crop.circle.badge.plus")
                            .accessibilityHidden(true)
                        Text("去选人设")
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .foregroundStyle(onPrimaryColor)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .background(primaryColor, in: Capsule(style: .continuous))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("phone.ta.pickPersona")
            }
            .phoneCard()
        }
    }

    /// 本地生成一条存回人设配置（上限 60 条，旧的自动挤掉）。
    private func generateTaEntry(persona: PersonaProfile) {
        var library = libraryStore.library
        guard let index = library.personas.firstIndex(where: { $0.id == persona.id }) else { return }
        var entries = library.personas[index].phoneEntries ?? []
        entries.insert(PhonePersonaCopy.makeEntry(persona: library.personas[index]), at: 0)
        library.personas[index].phoneEntries = Array(entries.prefix(60))
        libraryStore.replace(library)
    }

    private func deleteTaEntry(persona: PersonaProfile, entryID: UUID) {
        var library = libraryStore.library
        guard let index = library.personas.firstIndex(where: { $0.id == persona.id }) else { return }
        library.personas[index].phoneEntries?.removeAll { $0.id == entryID }
        libraryStore.replace(library)
    }
}

/// 小手机桌面像素小人小组件：连戳三下触发与输入栏挂件相同的互动
/// （聊天流系统小条 + 当前模型回一句话），气泡本地显示。
@MainActor
private struct DesktopPixelWidget: View {
    @Bindable var controller: ChatController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tapTimes: [Date] = []
    @State private var cooldownUntil: Date?
    @State private var bubbleText: String?
    @State private var bounce = false

    var body: some View {
        VStack(spacing: 2) {
            Button(action: handleTap) {
                PixelCompanionFigure(height: 72)
                    .scaleEffect(bounce ? 1.14 : 1)
                    .rotationEffect(.degrees(bounce ? -4 : 0))
                    .frame(width: 76, height: 76)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("像素小人，连点三下戳一戳")
            .accessibilityIdentifier("phone.desktop.pixelWidget")
            Text(bubbleText ?? "戳戳我")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                .lineLimit(1)
        }
    }

    private func handleTap() {
        let now = Date.now
        wiggle()
        if let cooldownUntil, now < cooldownUntil { return }
        if controller.isGenerating || controller.isLoading || controller.isImporting {
            tapTimes = []
            showBubble("等一下，我还没回完")
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        tapTimes = tapTimes.filter { now.timeIntervalSince($0) <= 1.5 }
        tapTimes.append(now)
        guard tapTimes.count >= 3 else {
            showBubble("戳了 \(tapTimes.count) 下…")
            return
        }
        tapTimes = []
        cooldownUntil = now.addingTimeInterval(8)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        showBubble(PixelPokeLines.bubble())
        controller.sendPixelPoke()
    }

    private func wiggle() {
        guard !reduceMotion else { return }
        withAnimation(.spring(response: 0.18, dampingFraction: 0.45)) { bounce = true }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(170))
            withAnimation(.spring(response: 0.28, dampingFraction: 0.55)) { bounce = false }
        }
    }

    private func showBubble(_ text: String) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { bubbleText = text }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.2))
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { bubbleText = nil }
        }
    }
}

/// 小手机卡片：玻璃质感（毛玻璃 + 主题 tint + 高光描边），壁纸透出。
private struct PhoneCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .amoreGlass(radius: 0,
                        tint: AmoreThemed.isActive ? AmoreThemed.primary : ChatTheme.accent)
    }
}

extension View {
    func phoneCard() -> some View { modifier(PhoneCardModifier()) }
}

// MARK: - 内置 app 页面（本地数据、可交互）

@MainActor private enum MiniColors {
    static var text: Color { AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text }
    static var muted: Color { AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted }
    static var primary: Color { AmoreThemed.isActive ? AmoreThemed.primary : ChatTheme.accent }
    static var onPrimary: Color { AmoreThemed.isActive ? AmoreThemed.onPrimary : .white }
}

@MainActor private func miniColor(_ key: MiniColorKey) -> Color {
    switch key {
    case .text: return MiniColors.text
    case .muted: return MiniColors.muted
    case .primary: return MiniColors.primary
    case .onPrimary: return MiniColors.onPrimary
    }
}

private enum MiniColorKey { case text, muted, primary, onPrimary }

@MainActor private func miniHeader(_ title: String, _ symbol: String) -> some View {
    HStack(spacing: 8) {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(miniColor(.primary))
            .accessibilityHidden(true)
        Text(title)
            .font(.system(size: 17, weight: .bold))
            .foregroundStyle(miniColor(.text))
        Spacer(minLength: 0)
    }
}

@MainActor private func miniAddRow(placeholder: String, text: Binding<String>,
                        buttonTitle: String = "添加",
                        action: @escaping () -> Void) -> some View {
    HStack(spacing: 8) {
        TextField(placeholder, text: text)
            .font(.system(size: 15))
            .foregroundStyle(miniColor(.text))
            .submitLabel(.done)
            .onSubmit(action)
            .padding(.horizontal, 12)
            .frame(minHeight: 40)
            .amoreGlass(radius: 12, tint: miniColor(.primary), thin: true, shadowRadius: 3)
        Button(action: action) {
            Text(buttonTitle)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(miniColor(.onPrimary))
                .padding(.horizontal, 14)
                .frame(minHeight: 40)
                .background(miniColor(.primary), in: Capsule(style: .continuous))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .opacity(text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1)
    }
}

/// 任务：勾选、新增、删除，进度条。
@MainActor
private struct MiniPhoneTasksPage: View {
    @State private var local = MiniPhoneLocalStore.shared
    @State private var newTitle = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            miniHeader("任务", "flag.fill")
            let done = local.data.tasks.filter { $0.done }.count
            let total = local.data.tasks.count
            VStack(alignment: .leading, spacing: 6) {
                Text(total == 0 ? "还没有任务" : "已完成 \(done) / \(total)")
                    .font(.system(size: 13))
                    .foregroundStyle(miniColor(.muted))
                ProgressView(value: total == 0 ? 0 : Double(done) / Double(total))
                    .tint(miniColor(.primary))
            }
            miniAddRow(placeholder: "新增任务…", text: $newTitle) { add() }
            if local.data.tasks.isEmpty {
                Text("想到要做的事，先记在这里，完成了就勾掉。")
                    .font(.system(size: 14)).foregroundStyle(miniColor(.muted))
            }
            ForEach(local.data.tasks) { task in
                HStack(spacing: 10) {
                    Button { toggle(task.id) } label: {
                        Image(systemName: task.done ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 22))
                            .foregroundStyle(task.done ? miniColor(.primary) : miniColor(.muted))
                            .frame(width: 32, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(task.done ? "标为未完成" : "标为完成")
                    Text(task.title)
                        .font(.system(size: 15))
                        .foregroundStyle(task.done ? miniColor(.muted) : miniColor(.text))
                        .strikethrough(task.done)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button { local.data.tasks.removeAll { $0.id == task.id } } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 14))
                            .foregroundStyle(miniColor(.muted))
                            .frame(width: 32, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("删除任务")
                }
            }
        }
        .phoneCard()
    }

    private func add() {
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        local.data.tasks.insert(MiniPhoneCheckItem(title: title), at: 0)
        newTitle = ""
    }

    private func toggle(_ id: UUID) {
        guard let index = local.data.tasks.firstIndex(where: { $0.id == id }) else { return }
        local.data.tasks[index].done.toggle()
    }
}

/// 钱包：余额、记一笔（收入/支出）、流水删除。本地记账，不接真实支付。
@MainActor
private struct MiniPhoneWalletPage: View {
    @State private var local = MiniPhoneLocalStore.shared
    @State private var title = ""
    @State private var amountText = ""
    @State private var isIncome = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            miniHeader("钱包", "wallet.pass.fill")
            VStack(alignment: .leading, spacing: 4) {
                Text("本地余额（记账）")
                    .font(.system(size: 13)).foregroundStyle(miniColor(.muted))
                Text(String(format: "¥%.2f", local.walletBalance))
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .foregroundStyle(miniColor(.text))
                    .monospacedDigit()
            }
            Picker("类型", selection: $isIncome) {
                Text("支出").tag(false)
                Text("收入").tag(true)
            }
            .pickerStyle(.segmented)
            HStack(spacing: 8) {
                TextField("名目，如奶茶", text: $title)
                    .font(.system(size: 15)).foregroundStyle(miniColor(.text))
                    .padding(.horizontal, 12).frame(minHeight: 40)
                    .amoreGlass(radius: 12, tint: miniColor(.primary), thin: true, shadowRadius: 3)
                TextField("金额", text: $amountText)
                    .keyboardType(.decimalPad)
                    .font(.system(size: 15)).foregroundStyle(miniColor(.text))
                    .padding(.horizontal, 12).frame(width: 96, height: 40)
                    .amoreGlass(radius: 12, tint: miniColor(.primary), thin: true, shadowRadius: 3)
            }
            Button { add() } label: {
                Text("记一笔")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(miniColor(.onPrimary))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(miniColor(.primary), in: Capsule(style: .continuous))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!canAdd)
            .opacity(canAdd ? 1 : 0.45)
            Divider()
            if local.data.wallet.isEmpty {
                Text("还没有流水，记下第一笔吧。")
                    .font(.system(size: 14)).foregroundStyle(miniColor(.muted))
            }
            ForEach(local.data.wallet) { entry in
                HStack(spacing: 10) {
                    Image(systemName: entry.amount >= 0 ? "arrow.down.circle.fill" : "arrow.up.circle.fill")
                        .foregroundStyle(entry.amount >= 0 ? miniColor(.primary) : miniColor(.muted))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title)
                            .font(.system(size: 15)).foregroundStyle(miniColor(.text))
                        Text(PhoneSpaceView.entryDateText(entry.createdAt))
                            .font(.system(size: 12)).foregroundStyle(miniColor(.muted))
                    }
                    Spacer(minLength: 0)
                    Text(String(format: "%@¥%.2f", entry.amount >= 0 ? "+" : "-", abs(entry.amount)))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(entry.amount >= 0 ? miniColor(.primary) : miniColor(.text))
                        .monospacedDigit()
                    Button { local.data.wallet.removeAll { $0.id == entry.id } } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 14)).foregroundStyle(miniColor(.muted))
                            .frame(width: 30, height: 34).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("删除流水")
                }
            }
            Text("只是小手机里的本地记账，不接真实支付。")
                .font(.system(size: 12)).foregroundStyle(miniColor(.muted))
        }
        .phoneCard()
    }

    private var canAdd: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (Double(amountText) ?? 0) > 0
    }

    private func add() {
        guard canAdd, let amount = Double(amountText) else { return }
        local.data.wallet.insert(
            MiniPhoneWalletEntry(
                title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                amount: isIncome ? amount : -amount),
            at: 0)
        title = ""
        amountText = ""
    }
}

/// 收藏：新增、删除、点星标置顶。
@MainActor
private struct MiniPhoneFavoritesPage: View {
    @State private var local = MiniPhoneLocalStore.shared
    @State private var newItem = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            miniHeader("收藏", "heart.fill")
            miniAddRow(placeholder: "收藏一句话或一个名字…", text: $newItem) { add() }
            if local.data.favorites.isEmpty {
                Text("还没有收藏，喜欢的东西先收进来。")
                    .font(.system(size: 14)).foregroundStyle(miniColor(.muted))
            }
            ForEach(local.data.favorites, id: \.self) { item in
                HStack(spacing: 10) {
                    Image(systemName: "heart.fill")
                        .foregroundStyle(miniColor(.primary))
                        .accessibilityHidden(true)
                    Text(item)
                        .font(.system(size: 15)).foregroundStyle(miniColor(.text))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button { pin(item) } label: {
                        Image(systemName: "pin")
                            .font(.system(size: 14)).foregroundStyle(miniColor(.muted))
                            .frame(width: 30, height: 34).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("置顶")
                    Button { local.data.favorites.removeAll { $0 == item } } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 14)).foregroundStyle(miniColor(.muted))
                            .frame(width: 30, height: 34).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("删除收藏")
                }
                .padding(12)
                .amoreGlass(radius: 16, tint: miniColor(.primary), thin: true, shadowRadius: 3)
            }
        }
        .phoneCard()
    }

    private func add() {
        let item = newItem.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !item.isEmpty, !local.data.favorites.contains(item) else { return }
        local.data.favorites.insert(item, at: 0)
        newItem = ""
    }

    private func pin(_ item: String) {
        local.data.favorites.removeAll { $0 == item }
        local.data.favorites.insert(item, at: 0)
    }
}

/// 小号分身：本地分身标识切换/新增/删除，不切换真实账号登录。
@MainActor
private struct MiniPhoneClonesPage: View {
    @State private var local = MiniPhoneLocalStore.shared
    @State private var newClone = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            miniHeader("小号分身", "person.2.fill")
            Text("当前分身：\(local.data.activeClone ?? "主号")")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(miniColor(.text))
            miniAddRow(placeholder: "新分身名字…", text: $newClone, buttonTitle: "新建") { add() }
            ForEach(local.data.clones, id: \.self) { clone in
                let active = local.data.activeClone == clone
                HStack(spacing: 10) {
                    PixelCompanionFigure(height: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(clone)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(miniColor(.text))
                        Text(active ? "正在使用这个分身" : "点右侧切换")
                            .font(.system(size: 12)).foregroundStyle(miniColor(.muted))
                    }
                    Spacer(minLength: 0)
                    if active {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(miniColor(.primary))
                            .accessibilityHidden(true)
                    } else {
                        Button("切换") { local.data.activeClone = clone }
                            .font(.system(size: 14, weight: .semibold))
                            .buttonStyle(.bordered)
                        Button { remove(clone) } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 14)).foregroundStyle(miniColor(.muted))
                                .frame(width: 30, height: 34).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("删除分身")
                    }
                }
                .padding(12)
                .amoreGlass(radius: 18, tint: miniColor(.primary), thin: true, shadowRadius: 3)
            }
            Text("分身只是小手机里的本地标识，不会切换或登录任何真实账号。")
                .font(.system(size: 12)).foregroundStyle(miniColor(.muted))
        }
        .phoneCard()
    }

    private func add() {
        let name = newClone.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !local.data.clones.contains(name) else { return }
        local.data.clones.append(name)
        newClone = ""
    }

    private func remove(_ clone: String) {
        local.data.clones.removeAll { $0 == clone }
        if local.data.activeClone == clone {
            local.data.activeClone = local.data.clones.first
        }
    }
}

/// 人设广场：本机人设列表，点选切换当前人设。
@MainActor
private struct MiniPhonePlazaPage: View {
    var onOpenPersona: () -> Void = {}
    @State private var libraryStore = ContextLibraryStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            miniHeader("人设广场", "person.3.fill")
            if libraryStore.library.personas.isEmpty {
                Text("还没有人设。去人设页新建或从市场导入一个吧。")
                    .font(.system(size: 14)).foregroundStyle(miniColor(.muted))
                Button { onOpenPersona() } label: {
                    Text("去选人设")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(miniColor(.onPrimary))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(miniColor(.primary), in: Capsule(style: .continuous))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            ForEach(libraryStore.library.personas) { persona in
                let selected = libraryStore.library.selectedPersonaID == persona.id
                Button { select(persona.id) } label: {
                    HStack(spacing: 12) {
                        Text(String((persona.name.isEmpty ? "TA" : persona.name).prefix(1)))
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(miniColor(.onPrimary))
                            .frame(width: 48, height: 48)
                            .background(miniColor(.primary).opacity(0.88),
                                        in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(persona.name.isEmpty ? "未命名人设" : persona.name)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(miniColor(.text))
                                .lineLimit(1)
                            Text(persona.description.isEmpty ? "暂无简介" : persona.description)
                                .font(.system(size: 13))
                                .foregroundStyle(miniColor(.muted))
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: 0)
                        if selected {
                            Label("使用中", systemImage: "checkmark.circle.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(miniColor(.primary))
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .amoreGlass(radius: 18, tint: miniColor(.primary), thin: true, shadowRadius: 3)
                    .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("phone.plaza.persona")
            }
            Button { onOpenPersona() } label: {
                Label("管理人设", systemImage: "slider.horizontal.3")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 42)
            }
            .buttonStyle(.bordered)
        }
        .phoneCard()
    }

    private func select(_ id: UUID) {
        var library = libraryStore.library
        library.selectedPersonaID = id
        libraryStore.replace(library)
    }
}

/// 番茄钟：选时长、开始/暂停/重置、进度环，结束震动提示。
@MainActor
private struct MiniPhonePomodoroPage: View {
    @State private var totalSeconds = 25 * 60
    @State private var remaining = 25 * 60
    @State private var running = false
    @State private var finished = false
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    private let choices = [5, 15, 25, 45]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            miniHeader("番茄钟", "timer")
            HStack(spacing: 8) {
                ForEach(choices, id: \.self) { minutes in
                    Button { setDuration(minutes) } label: {
                        Text("\(minutes) 分钟")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(totalSeconds == minutes * 60
                                             ? miniColor(.onPrimary) : miniColor(.text))
                            .frame(maxWidth: .infinity, minHeight: 38)
                            .background(totalSeconds == minutes * 60
                                        ? miniColor(.primary).opacity(0.92) : Color.clear,
                                        in: Capsule(style: .continuous))
                            .amoreGlass(radius: 999, tint: miniColor(.primary), thin: true, shadowRadius: 3)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            ZStack {
                Circle()
                    .stroke(miniColor(.primary).opacity(0.18), lineWidth: 14)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(miniColor(.primary),
                            style: StrokeStyle(lineWidth: 14, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 4) {
                    Text(timeText)
                        .font(.system(size: 44, weight: .bold, design: .rounded))
                        .foregroundStyle(miniColor(.text))
                        .monospacedDigit()
                    Text(finished ? "时间到，休息一下" : running ? "专注中…" : "准备开始")
                        .font(.system(size: 13))
                        .foregroundStyle(miniColor(.muted))
                }
            }
            .frame(width: 220, height: 220)
            .frame(maxWidth: .infinity)
            HStack(spacing: 12) {
                Button { toggle() } label: {
                    Label(running ? "暂停" : remaining < totalSeconds && !finished ? "继续" : "开始",
                          systemImage: running ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(miniColor(.onPrimary))
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(miniColor(.primary), in: Capsule(style: .continuous))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("phone.pomodoro.toggle")
                Button { reset() } label: {
                    Label("重置", systemImage: "arrow.counterclockwise")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
                .buttonStyle(.bordered)
            }
        }
        .phoneCard()
        .onReceive(timer) { _ in tick() }
    }

    private var progress: Double {
        totalSeconds == 0 ? 0 : Double(totalSeconds - remaining) / Double(totalSeconds)
    }
    private var timeText: String {
        String(format: "%02d:%02d", remaining / 60, remaining % 60)
    }

    private func setDuration(_ minutes: Int) {
        totalSeconds = minutes * 60
        remaining = totalSeconds
        running = false
        finished = false
    }

    private func toggle() {
        if finished { reset() }
        running.toggle()
        if running { finished = false }
    }

    private func reset() {
        remaining = totalSeconds
        running = false
        finished = false
    }

    private func tick() {
        guard running else { return }
        if remaining > 0 {
            remaining -= 1
        }
        if remaining == 0 {
            running = false
            finished = true
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }
}

/// 记忆墙：便签卡片墙，新增/删除。
@MainActor
private struct MiniPhoneMemoryPage: View {
    @State private var local = MiniPhoneLocalStore.shared
    @State private var newNote = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            miniHeader("记忆墙", "photo.on.rectangle.angled")
            miniAddRow(placeholder: "贴一张新便签…", text: $newNote, buttonTitle: "贴上") { add() }
            if local.data.memoryNotes.isEmpty {
                Text("墙上还空着，把想记住的小事贴上来。")
                    .font(.system(size: 14)).foregroundStyle(miniColor(.muted))
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12),
                                GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(local.data.memoryNotes) { note in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(note.text)
                            .font(.system(size: 14))
                            .foregroundStyle(miniColor(.text))
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        HStack {
                            Text(PhoneSpaceView.entryDateText(note.createdAt))
                                .font(.system(size: 11)).foregroundStyle(miniColor(.muted))
                            Spacer(minLength: 0)
                            Button { local.data.memoryNotes.removeAll { $0.id == note.id } } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 13)).foregroundStyle(miniColor(.muted))
                                    .frame(width: 28, height: 30).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("撕掉便签")
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .amoreGlass(radius: 16, tint: miniColor(.primary), thin: true, shadowRadius: 3)
                }
            }
        }
        .phoneCard()
    }

    private func add() {
        let text = newNote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        local.data.memoryNotes.insert(MiniPhoneMemoryNote(text: text), at: 0)
        newNote = ""
    }
}

/// 营养小票：今日热量、记一餐、删除，小票样式。
@MainActor
private struct MiniPhoneNutritionPage: View {
    @State private var local = MiniPhoneLocalStore.shared
    @State private var name = ""
    @State private var kcalText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            miniHeader("营养小票", "receipt.fill")
            VStack(alignment: .leading, spacing: 4) {
                Text("今日摄入")
                    .font(.system(size: 13)).foregroundStyle(miniColor(.muted))
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(local.todayKcal)")
                        .font(.system(size: 36, weight: .bold, design: .rounded))
                        .foregroundStyle(miniColor(.text))
                        .monospacedDigit()
                    Text("千卡")
                        .font(.system(size: 14)).foregroundStyle(miniColor(.muted))
                }
                ProgressView(value: min(1, Double(local.todayKcal) / 2000))
                    .tint(miniColor(.primary))
                Text("按每日 2000 千卡参考")
                    .font(.system(size: 12)).foregroundStyle(miniColor(.muted))
            }
            HStack(spacing: 8) {
                TextField("吃了什么", text: $name)
                    .font(.system(size: 15)).foregroundStyle(miniColor(.text))
                    .padding(.horizontal, 12).frame(minHeight: 40)
                    .amoreGlass(radius: 12, tint: miniColor(.primary), thin: true, shadowRadius: 3)
                TextField("千卡", text: $kcalText)
                    .keyboardType(.numberPad)
                    .font(.system(size: 15)).foregroundStyle(miniColor(.text))
                    .padding(.horizontal, 12).frame(width: 84, height: 40)
                    .amoreGlass(radius: 12, tint: miniColor(.primary), thin: true, shadowRadius: 3)
                Button { add() } label: {
                    Text("记上")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(miniColor(.onPrimary))
                        .padding(.horizontal, 14).frame(minHeight: 40)
                        .background(miniColor(.primary), in: Capsule(style: .continuous))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!canAdd)
                .opacity(canAdd ? 1 : 0.45)
            }
            Divider()
            if local.data.nutrition.isEmpty {
                Text("小票还空着，记下今天的第一餐。")
                    .font(.system(size: 14)).foregroundStyle(miniColor(.muted))
            }
            ForEach(local.data.nutrition) { entry in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.name)
                            .font(.system(size: 15)).foregroundStyle(miniColor(.text))
                        Text(PhoneSpaceView.entryDateText(entry.createdAt))
                            .font(.system(size: 12)).foregroundStyle(miniColor(.muted))
                    }
                    Spacer(minLength: 0)
                    Text("\(entry.kcal) 千卡")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(miniColor(.text))
                        .monospacedDigit()
                    Button { local.data.nutrition.removeAll { $0.id == entry.id } } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 14)).foregroundStyle(miniColor(.muted))
                            .frame(width: 30, height: 34).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("删除记录")
                }
            }
        }
        .phoneCard()
    }

    private var canAdd: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (Int(kcalText) ?? 0) > 0
    }

    private func add() {
        guard canAdd, let kcal = Int(kcalText) else { return }
        local.data.nutrition.insert(
            MiniPhoneNutritionEntry(
                name: name.trimmingCharacters(in: .whitespacesAndNewlines), kcal: kcal),
            at: 0)
        name = ""
        kcalText = ""
    }
}

/// 音乐：本地歌单、模拟播放进度、上一首/下一首、喜欢持久化（无声演示播放器）。
@MainActor
private struct MiniPhoneMusicPage: View {
    struct Song: Identifiable, Equatable {
        var id: String { title }
        var title: String
        var artist: String
        var seconds: Int
    }

    // 不内置假歌单：没有 AI/用户添加的歌曲时显示空状态。
    static let defaultSongs: [Song] = []

    var songs: [Song]
    @State private var local = MiniPhoneLocalStore.shared
    @State private var currentIndex = 0
    @State private var playing = false
    @State private var elapsed = 0
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var current: Song? {
        songs.indices.contains(currentIndex) ? songs[currentIndex] : songs.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            miniHeader("音乐", "music.note")
            if let current {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(miniColor(.primary).opacity(0.85))
                        Image(systemName: playing ? "waveform" : "music.note")
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundStyle(miniColor(.onPrimary))
                    }
                    .frame(width: 72, height: 72)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(current.title)
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(miniColor(.text))
                            .lineLimit(1)
                        Text(current.artist)
                            .font(.system(size: 13)).foregroundStyle(miniColor(.muted))
                        Text("\(timeText(elapsed)) / \(timeText(current.seconds))")
                            .font(.system(size: 12)).foregroundStyle(miniColor(.muted))
                            .monospacedDigit()
                    }
                    Spacer(minLength: 0)
                    Button { toggleLike(current.title) } label: {
                        Image(systemName: local.data.musicLikes.contains(current.title)
                              ? "heart.fill" : "heart")
                            .font(.system(size: 20))
                            .foregroundStyle(miniColor(.primary))
                            .frame(width: 40, height: 40).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("喜欢这首")
                }
                ProgressView(value: current.seconds == 0 ? 0
                             : Double(elapsed) / Double(current.seconds))
                    .tint(miniColor(.primary))
                HStack(spacing: 18) {
                    Spacer(minLength: 0)
                    Button { step(-1) } label: {
                        Image(systemName: "backward.fill")
                            .font(.system(size: 22)).foregroundStyle(miniColor(.text))
                            .frame(width: 48, height: 48).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("上一首")
                    Button { playing.toggle() } label: {
                        Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 52)).foregroundStyle(miniColor(.primary))
                            .frame(width: 60, height: 60).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(playing ? "暂停" : "播放")
                    .accessibilityIdentifier("phone.music.toggle")
                    Button { step(1) } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 22)).foregroundStyle(miniColor(.text))
                            .frame(width: 48, height: 48).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("下一首")
                    Spacer(minLength: 0)
                }
            }
            if songs.isEmpty {
                Text("还没有歌曲。用「让AI改」生成音乐 app 后，歌曲会出现在这里。")
                    .font(.system(size: 14)).foregroundStyle(miniColor(.muted))
            }
            Divider()
            ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                Button { play(index) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: index == currentIndex && playing
                              ? "speaker.wave.2.fill" : "music.note")
                            .foregroundStyle(index == currentIndex
                                             ? miniColor(.primary) : miniColor(.muted))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(song.title)
                                .font(.system(size: 15,
                                              weight: index == currentIndex ? .semibold : .regular))
                                .foregroundStyle(miniColor(.text))
                            Text(song.artist)
                                .font(.system(size: 12)).foregroundStyle(miniColor(.muted))
                        }
                        Spacer(minLength: 0)
                        if local.data.musicLikes.contains(song.title) {
                            Image(systemName: "heart.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(miniColor(.primary))
                                .accessibilityHidden(true)
                        }
                        Text(timeText(song.seconds))
                            .font(.system(size: 12)).foregroundStyle(miniColor(.muted))
                            .monospacedDigit()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Text("本地演示播放器：进度与喜欢会保存，不播放真实音频。")
                .font(.system(size: 12)).foregroundStyle(miniColor(.muted))
        }
        .phoneCard()
        .onReceive(timer) { _ in tick() }
    }

    private func timeText(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private func play(_ index: Int) {
        currentIndex = index
        elapsed = 0
        playing = true
    }

    private func step(_ delta: Int) {
        guard !songs.isEmpty else { return }
        currentIndex = (currentIndex + delta + songs.count) % songs.count
        elapsed = 0
    }

    private func toggleLike(_ title: String) {
        if local.data.musicLikes.contains(title) {
            local.data.musicLikes.removeAll { $0 == title }
        } else {
            local.data.musicLikes.append(title)
        }
    }

    private func tick() {
        guard playing, let current else { return }
        if elapsed < current.seconds {
            elapsed += 1
        } else {
            step(1)
        }
    }
}

// MARK: - AI 生成的假 app 页面（按 type 给本地页 + 可操作控件）

/// AI 假 app 统一外壳：内容页 + 编辑内容 + AI 刷新生成（微信/笔记有专属 AI 交互）。
@MainActor
private struct MiniPhoneAIAppPage: View {
    var app: MiniPhoneApp
    @Bindable var controller: ChatController
    var personaName: String
    var onExit: () -> Void = {}

    @State private var store = MiniPhoneAppStore.shared
    @State private var editingContent = false
    @State private var refreshing = false
    @State private var errorText: String?

    private var live: MiniPhoneApp {
        store.apps.first { $0.id == app.id } ?? app
    }

    var body: some View {
        VStack(alignment: .leading, spacing: live.type == "wechat" ? 0 : 14) {
            if live.type != "wechat" && live.type != "note" {
                HStack(spacing: 10) {
                    Button { editingContent = true } label: {
                        Label("编辑内容", systemImage: "pencil")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 40)
                    }
                    .buttonStyle(.bordered)
                    Button { refreshGenerate() } label: {
                        HStack(spacing: 6) {
                            if refreshing { ProgressView().controlSize(.small) }
                            Label(refreshing ? "生成中…" : "AI刷新生成",
                                  systemImage: "wand.and.stars")
                                .font(.system(size: 14, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity, minHeight: 40)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(refreshing)
                }
            }
            if let errorText {
                Label(errorText, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(ChatTheme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content
                .frame(maxWidth: .infinity,
                       maxHeight: live.type == "wechat" ? .infinity : nil,
                       alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: live.type == "wechat" ? .infinity : nil,
               alignment: .topLeading)
        .sheet(isPresented: $editingContent) {
            MiniPhoneContentEditor(app: live) { content in
                store.updateContent(live.id, content: content)
                editingContent = false
            }
            .amoreThemedSheet()
        }
    }

    @ViewBuilder private var content: some View {
        switch live.type {
        case "wechat":
            MiniPhoneWeChatPage(app: live, controller: controller, personaName: personaName, onExit: onExit)
        case "note":
            MiniPhoneNotePage(app: live, controller: controller, personaName: personaName)
        case "weather":
            MiniPhoneWeatherPage(app: live)
        case "date":
            MiniPhoneDatePage(app: live)
        case "music":
            MiniPhoneMusicPage(songs: Self.songs(from: live))
        default:
            MiniPhoneGenericPage(app: live)
        }
    }

    private static func songs(from app: MiniPhoneApp) -> [MiniPhoneMusicPage.Song] {
        let items = app.content.items ?? []
        guard !items.isEmpty else { return MiniPhoneMusicPage.defaultSongs }
        return items.map { item in
            let parts = item.components(separatedBy: " - ")
            return MiniPhoneMusicPage.Song(
                title: parts.first ?? item,
                artist: parts.count > 1 ? parts[1] : app.name,
                seconds: 200)
        }
    }

    /// AI 刷新生成：真调当前模型按内置提示词重新生成这个 app 的内容。
    private func refreshGenerate() {
        guard !refreshing else { return }
        refreshing = true
        errorText = nil
        let target = live
        Task { @MainActor in
            defer { refreshing = false }
            do {
                let reply = try await controller.structuredReply(
                    systemPrompt: AICustomize.miniPhoneSystemPrompt,
                    userPrompt: "重新生成一个 type=\(target.type)、名字叫「\(target.name)」的 app，"
                        + "内容换一套新的，不要和之前重复，只输出 JSON。")
                let apps = try AICustomize.parseMiniPhoneApps(reply)
                guard let first = apps.first else { throw AICustomizeError.noApps }
                store.updateContent(target.id, content: first.content, icon: first.icon)
            } catch {
                errorText = "刷新生成失败：\(error.localizedDescription) 可再点一次重试。"
            }
        }
    }
}

/// 通用内容编辑：标题/正文/列表（每行一条），保存回本地。
@MainActor
private struct MiniPhoneContentEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var bodyText: String
    @State private var itemsText: String
    let app: MiniPhoneApp
    var onSave: (MiniPhoneAppContent) -> Void

    init(app: MiniPhoneApp, onSave: @escaping (MiniPhoneAppContent) -> Void) {
        self.app = app
        self.onSave = onSave
        _title = State(initialValue: app.content.title ?? app.name)
        _bodyText = State(initialValue: app.content.body ?? "")
        _itemsText = State(initialValue: (app.content.items ?? []).joined(separator: "\n"))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("标题") { TextField("标题", text: $title) }
                Section("正文") {
                    TextField("正文", text: $bodyText, axis: .vertical).lineLimit(3...10)
                }
                Section("列表（每行一条）") {
                    TextField("列表", text: $itemsText, axis: .vertical).lineLimit(3...12)
                }
            }
            .navigationTitle("编辑内容")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        var content = app.content
                        content.title = title
                        content.body = bodyText
                        content.items = itemsText
                            .components(separatedBy: "\n")
                            .map { $0.trimmingCharacters(in: .whitespaces) }
                            .filter { !$0.isEmpty }
                        onSave(content)
                    }
                }
            }
        }
    }
}

/// 通用/任务/清单/钱包类：内容展示 + 勾选 + 新增/删除条目（持久化）。
@MainActor
private struct MiniPhoneGenericPage: View {
    var app: MiniPhoneApp
    @State private var store = MiniPhoneAppStore.shared
    @State private var checked: Set<String> = []
    @State private var newItem = ""

    private var live: MiniPhoneApp { store.apps.first { $0.id == app.id } ?? app }
    private var items: [String] { live.content.items ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            miniHeader(live.content.title ?? live.name, live.icon)
            if let body = live.content.body, !body.isEmpty {
                Text(body)
                    .font(.system(size: 15))
                    .foregroundStyle(miniColor(.text))
                    .fixedSize(horizontal: false, vertical: true)
            }
            miniAddRow(placeholder: "新增一条…", text: $newItem) { add() }
            if items.isEmpty {
                Text("还没有内容，点上方「编辑内容」或「AI刷新生成」补上。")
                    .font(.system(size: 14)).foregroundStyle(miniColor(.muted))
            }
            ForEach(items, id: \.self) { item in
                HStack(spacing: 10) {
                    Button { toggle(item) } label: {
                        Image(systemName: checked.contains(item)
                              ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 21))
                            .foregroundStyle(checked.contains(item)
                                             ? miniColor(.primary) : miniColor(.muted))
                            .frame(width: 32, height: 36).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(checked.contains(item) ? "标为未完成" : "标为完成")
                    Text(item)
                        .font(.system(size: 15))
                        .foregroundStyle(checked.contains(item) ? miniColor(.muted) : miniColor(.text))
                        .strikethrough(checked.contains(item))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button { remove(item) } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 14)).foregroundStyle(miniColor(.muted))
                            .frame(width: 30, height: 34).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("删除条目")
                }
            }
        }
        .phoneCard()
    }

    private func add() {
        let item = newItem.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !item.isEmpty else { return }
        store.updateItems(live.id, items: items + [item])
        newItem = ""
    }

    private func remove(_ item: String) {
        store.updateItems(live.id, items: items.filter { $0 != item })
        checked.remove(item)
    }

    private func toggle(_ item: String) {
        if checked.contains(item) { checked.remove(item) } else { checked.insert(item) }
    }
}

/// 天气卡：城市/温度/状况/预报列表，可本地刷新温度波动。
@MainActor
private struct MiniPhoneWeatherPage: View {
    var app: MiniPhoneApp
    @State private var temperature: Int

    init(app: MiniPhoneApp) {
        self.app = app
        let digits = (app.content.temperature ?? "22").filter { $0.isNumber || $0 == "-" }
        _temperature = State(initialValue: Int(digits) ?? 22)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            miniHeader(app.content.city ?? app.name, "cloud.sun.fill")
            HStack(alignment: .center, spacing: 16) {
                Image(systemName: "cloud.sun.fill")
                    .font(.system(size: 54))
                    .foregroundStyle(miniColor(.primary))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(temperature)°")
                        .font(.system(size: 52, weight: .semibold, design: .rounded))
                        .foregroundStyle(miniColor(.text))
                        .monospacedDigit()
                    Text(app.content.condition ?? "晴间多云")
                        .font(.system(size: 16)).foregroundStyle(miniColor(.muted))
                    Text("最高 \(temperature + 3)° · 最低 \(temperature - 5)°")
                        .font(.system(size: 13)).foregroundStyle(miniColor(.muted))
                }
                Spacer(minLength: 0)
            }
            Button {
                temperature += [-2, -1, 1, 2].randomElement() ?? 1
            } label: {
                Label("刷新天气", systemImage: "arrow.clockwise")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 40)
            }
            .buttonStyle(.bordered)
            Divider()
            let forecast = (app.content.items?.isEmpty == false)
                ? app.content.items!
                : ["今天 晴 \(temperature)°", "明天 多云 \(temperature + 1)°",
                   "后天 小雨 \(temperature - 3)°"]
            ForEach(forecast, id: \.self) { row in
                HStack(spacing: 10) {
                    Image(systemName: "cloud.sun")
                        .foregroundStyle(miniColor(.primary))
                        .accessibilityHidden(true)
                    Text(row)
                        .font(.system(size: 15)).foregroundStyle(miniColor(.text))
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 4)
            }
            Text("本地天气卡（AI 生成内容），不是实时气象数据。")
                .font(.system(size: 12)).foregroundStyle(miniColor(.muted))
        }
        .phoneCard()
    }
}

/// 日期页：今日大日期 + 本月日历网格 + 日程勾选/新增。
@MainActor
private struct MiniPhoneDatePage: View {
    var app: MiniPhoneApp
    @State private var store = MiniPhoneAppStore.shared
    @State private var checked: Set<String> = []
    @State private var newItem = ""

    private var live: MiniPhoneApp { store.apps.first { $0.id == app.id } ?? app }
    private var items: [String] { live.content.items ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            miniHeader(live.content.title ?? "日期", "calendar")
            VStack(alignment: .leading, spacing: 4) {
                Text(PhoneSpaceView.dateText(.now))
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(miniColor(.text))
                if let dateText = live.content.dateText, !dateText.isEmpty {
                    Text(dateText)
                        .font(.system(size: 14)).foregroundStyle(miniColor(.muted))
                }
            }
            calendarGrid
            Divider()
            Text("日程")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(miniColor(.text))
            miniAddRow(placeholder: "新增日程…", text: $newItem) { add() }
            if items.isEmpty {
                Text("今天没有日程，享受空白的一天。")
                    .font(.system(size: 14)).foregroundStyle(miniColor(.muted))
            }
            ForEach(items, id: \.self) { item in
                HStack(spacing: 10) {
                    Button {
                        if checked.contains(item) { checked.remove(item) }
                        else { checked.insert(item) }
                    } label: {
                        Image(systemName: checked.contains(item)
                              ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 21))
                            .foregroundStyle(checked.contains(item)
                                             ? miniColor(.primary) : miniColor(.muted))
                            .frame(width: 32, height: 36).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Text(item)
                        .font(.system(size: 15))
                        .foregroundStyle(checked.contains(item) ? miniColor(.muted) : miniColor(.text))
                        .strikethrough(checked.contains(item))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        store.updateItems(live.id, items: items.filter { $0 != item })
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 14)).foregroundStyle(miniColor(.muted))
                            .frame(width: 30, height: 34).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("删除日程")
                }
            }
        }
        .phoneCard()
    }

    private var calendarGrid: some View {
        let calendar = Calendar.current
        let now = Date.now
        let days = calendar.range(of: .day, in: .month, for: now)?.count ?? 30
        let today = calendar.component(.day, from: now)
        let first = calendar.date(from: calendar.dateComponents([.year, .month], from: now)) ?? now
        let leadingBlanks = (calendar.component(.weekday, from: first) + 5) % 7
        let cells: [Int?] = Array(repeating: nil, count: leadingBlanks)
            + (1...days).map { Optional($0) }
        return VStack(spacing: 8) {
            HStack(spacing: 0) {
                ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { day in
                    Text(day)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(miniColor(.muted))
                        .frame(maxWidth: .infinity)
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7),
                      spacing: 4) {
                ForEach(Array(cells.enumerated()), id: \.offset) { _, day in
                    if let day {
                        Text("\(day)")
                            .font(.system(size: 14,
                                          weight: day == today ? .bold : .regular))
                            .foregroundStyle(day == today ? miniColor(.onPrimary) : miniColor(.text))
                            .frame(width: 34, height: 34)
                            .background(day == today ? miniColor(.primary) : Color.clear,
                                        in: Circle())
                    } else {
                        Color.clear.frame(width: 34, height: 34)
                    }
                }
            }
        }
    }

    private func add() {
        let item = newItem.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !item.isEmpty else { return }
        store.updateItems(live.id, items: items + [item])
        newItem = ""
    }
}

/// 小手机仿微信（真仿深色微信：微信/通讯录/发现/我四 tab）。
/// 不内置任何假联系人/假消息/假动态：聊天列表与朋友圈初始为空，
/// 内容只来自用户真发、当前模型按人设真回复、自主模式真写。
@MainActor
private struct MiniPhoneWeChatPage: View {
    var app: MiniPhoneApp
    @Bindable var controller: ChatController
    var personaName: String
    var onExit: () -> Void = {}

    @State private var chatStore = MiniPhoneWeChatStore.shared
    @State private var libraryStore = ContextLibraryStore.shared
    @State private var tab = 0 // 0 微信 1 通讯录 2 发现 3 我
    @State private var search = ""
    @State private var openContact: MiniPhoneChatLine?
    @State private var showMoments = false
    @State private var draft = ""
    @State private var sending = false
    @State private var postingMoment = false
    @State private var errorText: String?
    @State private var failedText: String?
    @State private var notice: String?

    // 微信深色配色（固定，不跟主题走）
    private let wxBG = Color(red: 0.07, green: 0.07, blue: 0.07)
    private let wxCell = Color(red: 0.10, green: 0.10, blue: 0.10)
    private let wxBar = Color(red: 0.09, green: 0.09, blue: 0.09)
    private let wxSep = Color.white.opacity(0.08)
    private let wxText = Color.white
    private let wxMuted = Color(red: 0.55, green: 0.55, blue: 0.55)
    private let wxGreen = Color(red: 0.03, green: 0.76, blue: 0.38)
    private let wxBubbleOther = Color(red: 0.17, green: 0.17, blue: 0.17)

    /// 唯一真联系人：当前人设。不内置任何假联系人。
    private var contact: MiniPhoneChatLine {
        MiniPhoneChatLine(name: personaName, text: "", time: "")
    }

    private var contactKey: String {
        libraryStore.library.selectedPersona?.id.uuidString ?? personaName
    }
    private var messages: [MiniPhoneWeChatMessage] {
        chatStore.messages(appID: app.id, contact: contactKey, seed: "")
    }

    private var moments: [PhoneDiaryEntry] {
        (libraryStore.library.selectedPersona?.phoneEntries ?? [])
            .filter { $0.kindTitle == "动态" }
    }

    var body: some View {
        ZStack {
            wxBG.ignoresSafeArea()
            VStack(spacing: 0) {
                if let openContact {
                    conversation(openContact)
                } else if showMoments {
                    momentsPage
                } else {
                    tabHeader
                    ScrollView {
                        tabContent
                    }
                    .scrollDismissesKeyboard(.interactively)
                    bottomTabs
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(wxText)
        .accessibilityIdentifier("phone.wechat")
        .overlay(alignment: .bottom) {
            if let notice {
                Text(notice)
                    .font(.system(size: 13))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Color.black.opacity(0.85), in: Capsule())
                    .padding(.bottom, openContact == nil && !showMoments ? 72 : 24)
                    .transition(.opacity)
            }
        }
    }

    private func showNotice(_ text: String) {
        withAnimation { notice = text }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            withAnimation { if notice == text { notice = nil } }
        }
    }

    // MARK: 顶栏与底栏

    private var tabHeader: some View {
        ZStack {
            Text(["微信", "通讯录", "发现", "我"][tab])
                .font(.system(size: 17, weight: .semibold))
            HStack {
                Button { onExit() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("返回小手机桌面")
                .accessibilityIdentifier("phone.wechat.exit")
                Spacer(minLength: 0)
                if tab == 0 {
                    headerIcon("plus.circle", label: "更多") { showNotice("暂无内容") }
                } else if tab == 1 {
                    headerIcon("person.badge.plus", label: "添加朋友") { showNotice("暂无内容") }
                } else if tab == 2 {
                    headerIcon("camera", label: "发朋友圈") { showMoments = true }
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 48)
        .background(wxBar)
        .overlay(alignment: .bottom) { wxSep.frame(height: 0.5) }
    }

    private func headerIcon(_ symbol: String, label: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 20))
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var bottomTabs: some View {
        HStack(spacing: 0) {
            ForEach(Array(["微信", "通讯录", "发现", "我"].enumerated()), id: \.offset) { index, title in
                Button { tab = index; search = "" } label: {
                    VStack(spacing: 3) {
                        Image(systemName: ["message", "person.2", "safari", "person"][index])
                            .font(.system(size: 22))
                            .accessibilityHidden(true)
                        Text(title)
                            .font(.system(size: 11))
                    }
                    .foregroundStyle(tab == index ? wxGreen : Color(red: 0.75, green: 0.75, blue: 0.75))
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
            }
        }
        .padding(.bottom, 4)
        .background(wxBar)
        .overlay(alignment: .top) { wxSep.frame(height: 0.5) }
    }

    // MARK: 四个 tab

    @ViewBuilder private var tabContent: some View {
        switch tab {
        case 1: contactsTab
        case 2: discoverTab
        case 3: meTab
        default: chatsTab
        }
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14))
                .foregroundStyle(wxMuted)
                .accessibilityHidden(true)
            TextField("搜索", text: $search)
                .font(.system(size: 15))
                .foregroundStyle(wxText)
                .tint(wxGreen)
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(wxCell, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(wxBG)
    }

    private var chatsTab: some View {
        VStack(spacing: 0) {
            searchBar
            if messages.isEmpty {
                emptyState(icon: "message",
                           title: "暂无聊天",
                           hint: "去通讯录找\(personaName)聊一句，或开启人设自主模式，TA 会主动给你发消息。")
            } else if !search.isEmpty && !personaName.contains(search)
                        && !(messages.last?.text.contains(search) ?? false) {
                emptyState(icon: "magnifyingglass", title: "没有找到相关聊天", hint: "")
            } else {
                chatRow
            }
        }
    }

    private var chatRow: some View {
        Button { openContact = contact } label: {
            HStack(spacing: 12) {
                avatar(personaName, size: 48)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(personaName)
                            .font(.system(size: 17))
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        if let last = messages.last {
                            Text(Self.listTime(last.createdAt))
                                .font(.system(size: 12))
                                .foregroundStyle(wxMuted)
                        }
                    }
                    Text(messages.last?.text ?? "")
                        .font(.system(size: 14))
                        .foregroundStyle(wxMuted)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 68)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(wxCell)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("phone.wechat.contact")
        .overlay(alignment: .bottom) {
            wxSep.frame(height: 0.5).padding(.leading, 74)
        }
    }

    private var contactsTab: some View {
        VStack(spacing: 0) {
            searchBar
            entryRow(icon: "person.badge.plus", color: Color(red: 0.98, green: 0.62, blue: 0.18),
                     title: "新的朋友")
            entryRow(icon: "person.crop.circle", color: Color(red: 0.98, green: 0.62, blue: 0.18),
                     title: "仅聊天的朋友")
            entryRow(icon: "person.2.fill", color: wxGreen, title: "群聊")
            entryRow(icon: "tag.fill", color: Color(red: 0.05, green: 0.55, blue: 0.98),
                     title: "标签")
            entryRow(icon: "leaf.fill", color: Color(red: 0.05, green: 0.55, blue: 0.98),
                     title: "公众号", last: true)
            sectionHeader("星标朋友")
            if search.isEmpty || personaName.contains(search) {
                Button { openContact = contact } label: {
                    HStack(spacing: 12) {
                        avatar(personaName, size: 40)
                        Text(personaName).font(.system(size: 17))
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 56)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(wxCell)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("phone.wechat.contact")
            } else {
                emptyState(icon: "person", title: "没有找到这个联系人", hint: "")
            }
        }
    }

    private var discoverTab: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 10)
            discoverRow(icon: "camera.aperture",
                        color: Color(red: 0.95, green: 0.55, blue: 0.25),
                        title: "朋友圈", last: true) { showMoments = true }
            Color.clear.frame(height: 10)
            discoverRow(icon: "play.rectangle.fill",
                        color: Color(red: 0.98, green: 0.62, blue: 0.18), title: "视频号")
            discoverRow(icon: "dot.radiowaves.left.and.right",
                        color: Color(red: 0.98, green: 0.35, blue: 0.30), title: "直播", last: true)
            Color.clear.frame(height: 10)
            discoverRow(icon: "qrcode.viewfinder",
                        color: Color(red: 0.05, green: 0.55, blue: 0.98), title: "扫一扫")
            discoverRow(icon: "music.note",
                        color: Color(red: 0.98, green: 0.35, blue: 0.30), title: "听一听", last: true)
            Color.clear.frame(height: 10)
            discoverRow(icon: "eye",
                        color: Color(red: 0.98, green: 0.75, blue: 0.20), title: "看一看")
            discoverRow(icon: "magnifyingglass",
                        color: Color(red: 0.98, green: 0.35, blue: 0.30), title: "搜一搜", last: true)
            Color.clear.frame(height: 10)
            discoverRow(icon: "location.circle",
                        color: Color(red: 0.05, green: 0.55, blue: 0.98), title: "附近的人", last: true)
            Color.clear.frame(height: 10)
            discoverRow(icon: "gamecontroller.fill",
                        color: Color(red: 0.45, green: 0.75, blue: 0.30), title: "游戏")
            discoverRow(icon: "app.badge",
                        color: Color(red: 0.55, green: 0.45, blue: 0.95), title: "小程序", last: true)
        }
    }

    private var meTab: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                avatar("我", size: 64)
                VStack(alignment: .leading, spacing: 6) {
                    Text("主人")
                        .font(.system(size: 22, weight: .semibold))
                    Text("微信号：amore_\(personaName)")
                        .font(.system(size: 14))
                        .foregroundStyle(wxMuted)
                    Text("＋ 状态")
                        .font(.system(size: 13))
                        .foregroundStyle(wxMuted)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .overlay(Capsule().stroke(wxSep, lineWidth: 1))
                }
                Spacer(minLength: 0)
                Image(systemName: "qrcode")
                    .font(.system(size: 18))
                    .foregroundStyle(wxMuted)
                    .accessibilityHidden(true)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(wxMuted)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(wxCell)
            Color.clear.frame(height: 10)
            discoverRow(icon: "checkmark.circle", color: wxGreen, title: "服务", last: true)
            Color.clear.frame(height: 10)
            discoverRow(icon: "cube", color: Color(red: 0.98, green: 0.62, blue: 0.18), title: "收藏")
            discoverRow(icon: "photo", color: Color(red: 0.05, green: 0.55, blue: 0.98),
                        title: "朋友圈") { showMoments = true }
            discoverRow(icon: "face.smiling", color: Color(red: 0.98, green: 0.75, blue: 0.20),
                        title: "表情", last: true)
            Color.clear.frame(height: 10)
            discoverRow(icon: "gearshape.fill", color: Color(red: 0.05, green: 0.55, blue: 0.98),
                        title: "设置", last: true)
            Text("消息只存在本机，回复由当前模型按当前人设生成。")
                .font(.system(size: 12))
                .foregroundStyle(wxMuted)
                .padding(.top, 18)
        }
    }

    // MARK: 行与空状态

    private func avatar(_ name: String, size: CGFloat) -> some View {
        Text(String(name.prefix(1)))
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(wxGreen.opacity(0.85),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .accessibilityHidden(true)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13))
            .foregroundStyle(wxMuted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.top, 16).padding(.bottom, 6)
    }

    private func entryRow(icon: String, color: Color, title: String,
                          last: Bool = false) -> some View {
        Button { showNotice("暂无内容") } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(color, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .accessibilityHidden(true)
                Text(title).font(.system(size: 17))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(height: 56)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(wxCell)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) {
            if !last { wxSep.frame(height: 0.5).padding(.leading, 66) }
        }
    }

    private func discoverRow(icon: String, color: Color, title: String,
                             last: Bool = false,
                             action: (() -> Void)? = nil) -> some View {
        Button { if let action { action() } else { showNotice("暂无内容") } } label: {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 20))
                    .foregroundStyle(color)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                Text(title).font(.system(size: 17))
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(wxMuted)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .frame(height: 56)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(wxCell)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) {
            if !last { wxSep.frame(height: 0.5).padding(.leading, 58) }
        }
    }

    private func emptyState(icon: String, title: String, hint: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 40))
                .foregroundStyle(wxMuted.opacity(0.6))
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 15))
                .foregroundStyle(wxMuted)
            if !hint.isEmpty {
                Text(hint)
                    .font(.system(size: 13))
                    .foregroundStyle(wxMuted.opacity(0.8))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 36)
        .padding(.vertical, 64)
    }

    // MARK: 朋友圈（AI 真写，初始为空）

    private var momentsPage: some View {
        VStack(spacing: 0) {
            ZStack {
                Text("朋友圈").font(.system(size: 17, weight: .semibold))
                HStack {
                    Button { showMoments = false } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 40, height: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("返回")
                    Spacer(minLength: 0)
                    headerIcon("camera", label: "让\(personaName)发朋友圈") { postMoment() }
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 48)
            .background(wxBar)
            .overlay(alignment: .bottom) { wxSep.frame(height: 0.5) }
            ScrollView {
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        Spacer(minLength: 0)
                        Text(personaName)
                            .font(.system(size: 17, weight: .semibold))
                            .shadow(color: .black.opacity(0.6), radius: 3, y: 1)
                        avatar(personaName, size: 64)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 72)
                    .padding(.bottom, 16)
                    .frame(maxWidth: .infinity)
                    .background(Color(red: 0.16, green: 0.16, blue: 0.18))
                    if postingMoment {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small).tint(wxMuted)
                            Text("\(personaName) 正在写朋友圈…")
                                .font(.system(size: 13)).foregroundStyle(wxMuted)
                        }
                        .padding(.vertical, 16)
                    }
                    if moments.isEmpty && !postingMoment {
                        emptyState(icon: "camera", title: "暂无动态",
                                   hint: "\(personaName) 还没有发过朋友圈。点右上角相机让 TA 现在写一条，或开启自主模式等 TA 自己发。")
                    }
                    ForEach(moments) { entry in
                        HStack(alignment: .top, spacing: 12) {
                            avatar(personaName, size: 42)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(personaName)
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(Color(red: 0.45, green: 0.62, blue: 0.85))
                                if !entry.title.isEmpty {
                                    Text(entry.title)
                                        .font(.system(size: 15, weight: .semibold))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Text(entry.body)
                                    .font(.system(size: 15))
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(PhoneSpaceView.entryDateText(entry.createdAt))
                                    .font(.system(size: 12))
                                    .foregroundStyle(wxMuted)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(alignment: .bottom) {
                            wxSep.frame(height: 0.5).padding(.leading, 70)
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    /// 让当前模型按人设真写一条朋友圈并落盘（不写模板假动态）。
    private func postMoment() {
        guard !postingMoment, let owner = libraryStore.library.selectedPersona else { return }
        postingMoment = true
        Task { @MainActor in
            defer { postingMoment = false }
            do {
                let system = AICustomize.personaSystemPrompt(
                    extra: "你正在小手机的仿微信里发朋友圈。只输出朋友圈正文，"
                        + "像真人发动态一样自然、贴合人设和当下心情，30到80字，不要标题不要解释。",
                    query: "发朋友圈",
                    sessions: controller.sessions,
                    currentSessionID: controller.currentID)
                let reply = try await controller.structuredReply(
                    systemPrompt: system,
                    userPrompt: "请以\(personaName)的身份现在发一条朋友圈，只输出正文。")
                let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { throw AICustomizeError.emptyReply }
                var library = libraryStore.library
                guard let index = library.personas.firstIndex(where: { $0.id == owner.id })
                else { throw AICustomizeError.emptyReply }
                var entries = library.personas[index].phoneEntries ?? []
                entries.insert(PhoneDiaryEntry(kind: "动态", title: "", body: text,
                                               createdAt: .now, updatedAt: .now), at: 0)
                library.personas[index].phoneEntries = Array(entries.prefix(60))
                libraryStore.replace(library)
            } catch {
                showNotice("发朋友圈失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: 对话页（真 AI）

    private func conversation(_ contact: MiniPhoneChatLine) -> some View {
        VStack(spacing: 0) {
            ZStack {
                Text(contact.name).font(.system(size: 17, weight: .semibold))
                HStack {
                    Button { openContact = nil } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 40, height: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("返回微信")
                    .accessibilityIdentifier("phone.wechat.back")
                    Spacer(minLength: 0)
                    headerIcon("ellipsis", label: "聊天信息") { showNotice("暂无内容") }
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 48)
            .background(wxBar)
            .overlay(alignment: .bottom) { wxSep.frame(height: 0.5) }

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 16) {
                        if messages.isEmpty {
                            emptyState(icon: "message", title: "还没有消息",
                                       hint: "发一句打招呼吧，\(contact.name) 会按人设真回复。")
                        }
                        ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                            if index == 0
                                || message.createdAt.timeIntervalSince(messages[index - 1].createdAt) > 300 {
                                Text(Self.chatTime(message.createdAt))
                                    .font(.system(size: 12))
                                    .foregroundStyle(wxMuted)
                            }
                            bubble(message, contact: contact)
                                .id(message.id)
                        }
                        if sending {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small).tint(wxMuted)
                                Text("\(contact.name) 正在输入…")
                                    .font(.system(size: 13)).foregroundStyle(wxMuted)
                            }
                        }
                        if let errorText {
                            VStack(alignment: .leading, spacing: 8) {
                                Label(errorText, systemImage: "exclamationmark.triangle.fill")
                                    .font(.system(size: 13))
                                    .foregroundStyle(Color(red: 0.98, green: 0.45, blue: 0.40))
                                    .fixedSize(horizontal: false, vertical: true)
                                if failedText != nil {
                                    Button { retry(contact) } label: {
                                        Label("重试发送", systemImage: "arrow.clockwise")
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(wxGreen)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(sending)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 16)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: messages.count) {
                    if let last = messages.last {
                        withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
                .onAppear {
                    if let last = messages.last {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }

            inputBar(contact)
        }
        .onAppear {
            chatStore.migrate(appID: app.id, from: contact.name, to: contactKey); chatStore.seedIfNeeded(appID: app.id, contact: contactKey, seed: "")
        }
    }

    private func inputBar(_ contact: MiniPhoneChatLine) -> some View {
        let hasText = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(alignment: .bottom, spacing: 10) {
            Button { showNotice("暂无内容") } label: {
                Image(systemName: "mic.circle")
                    .font(.system(size: 30))
                    .foregroundStyle(Color(red: 0.85, green: 0.85, blue: 0.85))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("语音")
            TextField("", text: $draft, axis: .vertical)
                .lineLimit(1...4)
                .font(.system(size: 16))
                .foregroundStyle(wxText)
                .tint(wxGreen)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(wxCell, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .accessibilityIdentifier("phone.wechat.input")
            if hasText {
                Button { send(contact) } label: {
                    Text("发送")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .frame(height: 38)
                        .background(wxGreen, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(sending)
                .accessibilityIdentifier("phone.wechat.send")
            } else {
                Button { showNotice("暂无内容") } label: {
                    Image(systemName: "face.smiling")
                        .font(.system(size: 30))
                        .foregroundStyle(Color(red: 0.85, green: 0.85, blue: 0.85))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("表情")
                Button { showNotice("暂无内容") } label: {
                    Image(systemName: "plus.circle")
                        .font(.system(size: 30))
                        .foregroundStyle(Color(red: 0.85, green: 0.85, blue: 0.85))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("更多功能")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(wxBar)
        .overlay(alignment: .top) { wxSep.frame(height: 0.5) }
    }

    private func bubble(_ message: MiniPhoneWeChatMessage,
                        contact: MiniPhoneChatLine) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if message.fromMe {
                Spacer(minLength: 52)
                Text(message.text)
                    .font(.system(size: 16))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .background(wxGreen,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .fixedSize(horizontal: false, vertical: true)
                avatar("我", size: 40)
            } else {
                avatar(contact.name, size: 40)
                if let file = message.voiceFileName {
                    Button {
                        try? VoiceClipPlayer.shared.toggle(
                            messageID: message.id,
                            clip: VoiceClip(fileName: file,
                                            duration: message.voiceDuration ?? 1,
                                            transcript: message.text))
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "speaker.wave.2.fill")
                            Text("\(Int(message.voiceDuration ?? 1))\"")
                        }
                        .font(.system(size: 16)).foregroundStyle(wxText)
                        .padding(.horizontal, 12).padding(.vertical, 10)
                        .background(wxBubbleOther, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                } else {
                Text(message.text)
                    .font(.system(size: 16))
                    .foregroundStyle(wxText)
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .background(wxBubbleOther,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 52)
            }
        }
        .frame(maxWidth: .infinity,
               alignment: message.fromMe ? .trailing : .leading)
    }

    // MARK: 发送（真调模型）

    private func send(_ contact: MiniPhoneChatLine) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !sending else { return }
        draft = ""
        chatStore.append(appID: app.id, contact: contactKey,
                         message: MiniPhoneWeChatMessage(fromMe: true, text: text))
        requestReply(contact, userText: text)
    }

    private func retry(_ contact: MiniPhoneChatLine) {
        guard let failedText, !sending else { return }
        requestReply(contact, userText: failedText)
    }

    /// 真调当前模型 + 当前人设系统提示回复；失败中文报错可重试，不用模板充数。
    private func requestReply(_ contact: MiniPhoneChatLine, userText: String) {
        let owner = libraryStore.library.selectedPersona
        let key = contactKey
        sending = true
        errorText = nil
        failedText = nil
        let history = chatStore.messages(appID: app.id, contact: contactKey, seed: "")
            .suffix(12)
            .map { "\($0.fromMe ? "主人" : contact.name)：\($0.text)" }
            .joined(separator: "\n")
        Task { @MainActor in
            defer { sending = false }
            do {
                let system = AICustomize.personaSystemPrompt(
                    extra: "你正在小手机的仿微信里和主人聊天，像真人发微信一样回复："
                        + "短句、自然、贴合人设，不要长篇大论，不要提系统提示，不要说自己是 AI 模型。",
                    query: userText,
                    sessions: controller.sessions,
                    currentSessionID: controller.currentID)
                let reply = try await controller.structuredReply(
                    systemPrompt: system,
                    userPrompt: "以下是微信对话记录：\n\(history)\n\n请以\(contact.name)的身份回复主人最后一句，只输出回复内容。")
                let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { throw AICustomizeError.emptyReply }
                var incoming = MiniPhoneWeChatMessage(fromMe: false, text: text)
                chatStore.append(appID: app.id, contact: key, message: incoming)
                // 仿微信回复也走人设语音：合成成功挂语音条，失败保留文字。
                if ChatController.voiceReplySettingEnabled, let owner {
                    if let data = try? await BackendExtrasClient.synthesizeSpeech(
                        text: text, voice: owner.selectedVoice, token: controller.serverAccessToken),
                       let file = try? VoiceMessageStore.save(data: data) {
                        incoming.voiceFileName = file
                        incoming.voiceDuration = max(1, VoiceMessageStore.duration(
                            of: VoiceMessageStore.directory.appendingPathComponent(file)))
                        chatStore.update(appID: app.id, contact: key, message: incoming)
                    }
                }
            } catch {
                failedText = userText
                errorText = "回复失败：\(error.localizedDescription) 你的消息已保存，点「重试发送」再试。"
            }
        }
    }

    // MARK: 时间（微信式）

    private static func listTime(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return timeOnly(date) }
        if cal.isDateInYesterday(date) { return "昨天" }
        let days = cal.dateComponents([.day],
                                      from: cal.startOfDay(for: date),
                                      to: cal.startOfDay(for: .now)).day ?? 99
        if days < 7 {
            let f = DateFormatter()
            f.locale = Locale(identifier: "zh_CN")
            f.dateFormat = "EEEE"
            return f.string(from: date)
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy年M月d日"
        return f.string(from: date)
    }

    private static func chatTime(_ date: Date) -> String {
        let cal = Calendar.current
        let hour = cal.component(.hour, from: date)
        let period = hour < 6 ? "凌晨" : hour < 12 ? "上午" : hour < 18 ? "下午" : "晚上"
        if cal.isDateInToday(date) { return "\(period) \(timeOnly(date))" }
        if cal.isDateInYesterday(date) { return "昨天 \(period) \(timeOnly(date))" }
        return "\(listTime(date)) \(period) \(timeOnly(date))"
    }

    private static func timeOnly(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "h:mm"
        return f.string(from: date)
    }
}

/// 笔记 app：AI 能以人设视角写自己的笔记（按钮/打开时自动），用户可看/删/新建/编辑。
@MainActor
private struct MiniPhoneNotePage: View {
    var app: MiniPhoneApp
    @Bindable var controller: ChatController
    var personaName: String

    @State private var noteStore = MiniPhoneNoteStore.shared
    @State private var editing: MiniPhoneNoteEntry?
    @State private var creating = false
    @State private var generating = false
    @State private var errorText: String?

    private var entries: [MiniPhoneNoteEntry] {
        noteStore.entries(appID: app.id,
                          seedTitle: app.content.title ?? "",
                          seedBody: app.content.body ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            miniHeader(app.content.title ?? "笔记", "note.text")
            HStack(spacing: 10) {
                Button { generateAINote() } label: {
                    HStack(spacing: 6) {
                        if generating { ProgressView().controlSize(.small) }
                        Label(generating ? "AI 正在写…" : "让\(personaName)写笔记",
                              systemImage: "wand.and.stars")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 42)
                }
                .buttonStyle(.borderedProminent)
                .disabled(generating)
                .accessibilityIdentifier("phone.note.aiWrite")
                Button { creating = true } label: {
                    Label("新建", systemImage: "plus")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 42)
                }
                .buttonStyle(.bordered)
            }
            Toggle("打开时让\(personaName)自动写一篇（每天最多一篇）",
                   isOn: Binding(
                    get: { noteStore.autoWriteEnabled(appID: app.id) },
                    set: { noteStore.setAutoWrite(appID: app.id, enabled: $0) }))
                .font(.system(size: 14))
                .foregroundStyle(miniColor(.text))
            if let errorText {
                VStack(alignment: .leading, spacing: 8) {
                    Label(errorText, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(ChatTheme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                    Button { generateAINote() } label: {
                        Label("重试", systemImage: "arrow.clockwise")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    .disabled(generating)
                }
            }
            if entries.isEmpty {
                Text("还没有笔记。点「新建」写自己的，或让\(personaName)写一篇。")
                    .font(.system(size: 14)).foregroundStyle(miniColor(.muted))
            }
            ForEach(entries) { entry in
                Button { editing = entry } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(entry.title.isEmpty ? "无标题" : entry.title)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(miniColor(.text))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            Text(entry.isAI ? "\(entry.author) · AI自写" : "我写的")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(miniColor(.onPrimary))
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(miniColor(.primary).opacity(entry.isAI ? 0.95 : 0.55),
                                            in: Capsule())
                        }
                        Text(entry.body)
                            .font(.system(size: 14))
                            .foregroundStyle(miniColor(.muted))
                            .lineLimit(4)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(PhoneSpaceView.entryDateText(entry.updatedAt))
                            .font(.system(size: 11)).foregroundStyle(miniColor(.muted))
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .amoreGlass(radius: 18, tint: miniColor(.primary), thin: true, shadowRadius: 3)
                    .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button(role: .destructive) {
                        noteStore.remove(appID: app.id, entryID: entry.id)
                    } label: {
                        Label("删除这篇笔记", systemImage: "trash")
                    }
                }
                .accessibilityIdentifier("phone.note.entry")
            }
        }
        .phoneCard()
        .sheet(item: $editing) { entry in
            MiniPhoneNoteEditor(initial: entry, isNew: false) { saved in
                noteStore.upsert(appID: app.id, entry: saved)
                editing = nil
            } onDelete: {
                noteStore.remove(appID: app.id, entryID: entry.id)
                editing = nil
            }
            .amoreThemedSheet()
        }
        .sheet(isPresented: $creating) {
            MiniPhoneNoteEditor(initial: MiniPhoneNoteEntry(author: "我"), isNew: true) { saved in
                noteStore.upsert(appID: app.id, entry: saved)
                creating = false
            } onDelete: { creating = false }
            .amoreThemedSheet()
        }
        .onAppear {
            noteStore.seedIfNeeded(appID: app.id,
                                   seedTitle: app.content.title ?? "",
                                   seedBody: app.content.body ?? "")
        }
        .task {
            // 自动写：打开笔记页时若开启且今天还没 AI 笔记，真调模型写一篇。
            if noteStore.autoWriteEnabled(appID: app.id),
               !noteStore.hasAINoteToday(appID: app.id) {
                generateAINote()
            }
        }
    }

    private struct AINotePayload: Decodable {
        var title: String?
        var body: String?
    }

    /// 真调当前模型 + 人设视角生成笔记；失败中文报错可重试，不用模板充数。
    private func generateAINote() {
        guard !generating else { return }
        generating = true
        errorText = nil
        let recent = entries.prefix(6)
            .map { "- \($0.title)：\(String($0.body.prefix(40)))" }
            .joined(separator: "\n")
        Task { @MainActor in
            defer { generating = false }
            do {
                let system = AICustomize.personaSystemPrompt(
                    extra: "你正在小手机的笔记 app 里写自己的笔记，是你私下记给自己看的，"
                        + "可以写今天的心情、想起主人的小事、悄悄话。只输出一个 JSON 对象，"
                        + "不要解释、不要 markdown 代码块。已有笔记摘要（不要重复）：\n"
                        + (recent.isEmpty ? "（暂无）" : recent),
                    query: "笔记",
                    sessions: controller.sessions,
                    currentSessionID: controller.currentID)
                let reply = try await controller.structuredReply(
                    systemPrompt: system,
                    userPrompt: "以你的视角写一篇新笔记，输出 {\"title\":\"标题\",\"body\":\"正文，80-220字\"}。")
                let data = try AICustomize.extractJSON(reply)
                guard let payload = try? JSONDecoder().decode(AINotePayload.self, from: data),
                      let body = payload.body?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !body.isEmpty else {
                    throw AICustomizeError.invalidJSON
                }
                noteStore.upsert(
                    appID: app.id,
                    entry: MiniPhoneNoteEntry(
                        title: (payload.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                        body: body, author: personaName, isAI: true))
            } catch {
                errorText = "AI 写笔记失败：\(error.localizedDescription) 可点「重试」再试。"
            }
        }
    }
}

@MainActor
private struct MiniPhoneNoteEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var value: MiniPhoneNoteEntry
    let isNew: Bool
    var onSave: (MiniPhoneNoteEntry) -> Void
    var onDelete: () -> Void

    init(initial: MiniPhoneNoteEntry, isNew: Bool,
         onSave: @escaping (MiniPhoneNoteEntry) -> Void,
         onDelete: @escaping () -> Void) {
        _value = State(initialValue: initial)
        self.isNew = isNew
        self.onSave = onSave
        self.onDelete = onDelete
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("标题") { TextField("标题", text: $value.title) }
                Section("正文") {
                    TextField("写点什么…", text: $value.body, axis: .vertical)
                        .lineLimit(8...20)
                }
                Section {
                    Text("作者：\(value.author)\(value.isAI ? "（AI自写，可编辑）" : "")")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if !isNew {
                    Section {
                        Button("删除这篇笔记", role: .destructive) { onDelete() }
                    }
                }
            }
            .navigationTitle(isNew ? "新建笔记" : "编辑笔记")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { onSave(value) }
                        .disabled(value.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                  && value.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

/// 我的日记编辑：标题 + 正文，保存/删除都在本机。
private struct PhoneDiaryEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var value: PhoneDiaryEntry
    let isNew: Bool
    let onSave: (PhoneDiaryEntry) -> Void
    let onDelete: () -> Void

    init(initial: PhoneDiaryEntry, isNew: Bool,
         onSave: @escaping (PhoneDiaryEntry) -> Void,
         onDelete: @escaping () -> Void) {
        _value = State(initialValue: initial)
        self.isNew = isNew
        self.onSave = onSave
        self.onDelete = onDelete
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("标题") {
                    TextField("给今天起个标题", text: $value.title)
                }
                Section("正文") {
                    TextField("写点什么…", text: $value.body, axis: .vertical)
                        .lineLimit(8...20)
                }
                if !isNew {
                    Section {
                        Button("删除这篇日记", role: .destructive) { onDelete() }
                    }
                }
            }
            .navigationTitle(isNew ? "写日记" : "编辑日记")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { onSave(value) }
                        .disabled(value.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                  && value.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

/// 待办编辑：改标题或删除。
private struct PhoneTodoEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    let onSave: (String) -> Void
    let onDelete: () -> Void

    init(initial: PhoneTodoItem,
         onSave: @escaping (String) -> Void,
         onDelete: @escaping () -> Void) {
        _title = State(initialValue: initial.title)
        self.onSave = onSave
        self.onDelete = onDelete
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("待办") {
                    TextField("待办内容", text: $title, axis: .vertical)
                        .lineLimit(1...4)
                }
                Section {
                    Button("删除这条待办", role: .destructive) { onDelete() }
                }
            }
            .navigationTitle("编辑待办")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { onSave(title) }
                        .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
