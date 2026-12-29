import SwiftUI
import UIKit

@MainActor
struct MembershipView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(BackendAuthStore.self) private var backend
    @State private var plans: [MembershipPlan] = []
    @State private var providers: [MembershipProvider] = []
    @State private var selectedProvider = ""
    @State private var busy = false
    @State private var error = ""
    @State private var notice = ""
    @State private var poll: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            List {
                if !notice.isEmpty {
                    Section {
                        Text(notice).font(.footnote)
                            .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.accentText : Color.green)
                            .amorePinkSecondaryRow()
                    }
                }
                if !error.isEmpty {
                    Section {
                        Text(error).font(.footnote).foregroundStyle(.red)
                            .amorePinkSecondaryRow()
                    }
                }
                Section {
                    if let user = backend.user {
                        if let plan = user.membershipPlan, let expires = user.membershipExpiresAt {
                            membershipRow("当前会员", value: plan)
                            membershipRow("到期", value: beijing(expires))
                        } else {
                            Text("当前没有按时间会员；按量套餐购买后直接增加 Token 余额。")
                                .font(.footnote).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : Color.secondary)
                                .amorePinkSecondaryRow()
                        }
                        membershipRow("Token 余额", value: String(user.tokenBalance))
                    }
                } header: { membershipHeader("会员状态") }

                if providers.count > 1 {
                    Section {
                        Picker("支付通道", selection: $selectedProvider) {
                            ForEach(providers) { p in Text(p.name).tag(p.code) }
                        }
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : Color.primary)
                        .amorePinkSecondaryRow()
                    } header: { membershipHeader("支付方式") }
                }

                Section {
                    if plans.isEmpty && !busy {
                        Text("后台暂未配置可购买套餐。").font(.footnote).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : Color.secondary)
                            .amorePinkSecondaryRow()
                    }
                    ForEach(plans) { plan in
                        Button {
                            buy(plan)
                        } label: {
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(plan.name).font(.headline)
                                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : Color.accentColor)
                                    if !plan.description.isEmpty {
                                        Text(plan.description).font(.caption).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : Color.secondary)
                                    }
                                    Text(plan.isTime ? "按到期时间 · \(plan.durationDays) 天"
                                                     : "按 Token 量 · \(plan.quotaTokens) Token")
                                        .font(.caption2).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : Color(uiColor: .tertiaryLabel))
                                }
                                Spacer()
                                Text(plan.priceText).font(.headline)
                                    .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.accentText : Color.accentColor)
                            }
                        }
                        .disabled(busy || selectedProvider.isEmpty)
                        .amorePinkSecondaryRow()
                    }
                } header: { membershipHeader("购买套餐") }
                Section {
                    Text("支付成功后按北京时间计算会员到期；按量套餐直接发放 Token。支付回调由服务器验签，客户端只轮询订单状态。")
                        .font(.caption2).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : Color.secondary)
                        .amorePinkSecondaryRow()
                }
            }
            .amorePinkSecondaryList()
            .navigationTitle("会员与充值")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .overlay { if busy { ProgressView() } }
            .task { await load() }
            .onDisappear { poll?.cancel(); poll = nil }
        }
        .amoreThemedSheet()
    }

    /// 粉时组头用 muted 粉、行标签/值用深字；非粉保持系统默认色。
    private func membershipHeader(_ title: String) -> some View {
        Text(title)
            .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : Color.secondary)
    }

    private func membershipRow(_ title: String, value: String) -> some View {
        LabeledContent {
            Text(value)
                .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : Color.secondary)
        } label: {
            Text(title)
                .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : Color.primary)
        }
        .amorePinkSecondaryRow()
    }

    private func load() async {
        busy = true; error = ""
        do {
            async let p = backend.membershipPlans()
            async let q = backend.membershipProviders()
            let (loadedPlans, loadedProviders) = try await (p, q)
            plans = loadedPlans
            providers = loadedProviders.filter(\.enabled)
            if selectedProvider.isEmpty { selectedProvider = providers.first?.code ?? "" }
        } catch { self.error = error.localizedDescription }
        busy = false
    }

    private func buy(_ plan: MembershipPlan) {
        guard !busy, !selectedProvider.isEmpty else { return }
        busy = true; error = ""; notice = ""
        Task {
            do {
                let order = try await backend.createMembershipOrder(planID: plan.id, provider: selectedProvider)
                guard let raw = order.payUrl, let url = URL(string: raw) else {
                    throw MarketError.server("支付链接无效。")
                }
                AppReturnService.shared.allowExit(for: 180)
                await UIApplication.shared.open(url)
                notice = "已打开支付页；完成后会自动刷新。"
                startPolling(order.orderNo)
            } catch { self.error = error.localizedDescription }
            busy = false
        }
    }

    private func startPolling(_ orderNo: String) {
        poll?.cancel()
        poll = Task {
            for _ in 0..<60 {
                try? await Task.sleep(for: .seconds(3))
                if Task.isCancelled { return }
                guard let order = try? await backend.membershipOrder(orderNo: orderNo) else { continue }
                if order.isPaid {
                    await backend.refreshUser()
                    notice = order.mode == "TIME" ? "支付成功，会员已按北京时间延长。" : "支付成功，Token 已发放。"
                    return
                }
            }
        }
    }

    private func beijing(_ value: String) -> String {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        let normalized = value.replacingOccurrences(of: #"(\.\d{3})\d+"#, with: "$1", options: .regularExpression)
        guard let date = fractional.date(from: normalized) ?? plain.date(from: normalized) else { return value }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date) + "（北京时间）"
    }
}