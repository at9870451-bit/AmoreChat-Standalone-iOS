import SwiftUI
import UIKit

@MainActor
struct BackendAccountView: View {
    @Bindable var controller: ChatController
    @Environment(BackendAuthStore.self) private var backend
    @State private var showsLogout = false
    @State private var showsAvatarEditor = false
    @State private var showsAuthentication = false
    @State private var showsNetworkVerification = false
    @State private var showsMembership = false

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if backend.user == nil || backend.requiresReauthentication || showsAuthentication {
                    accountCard {
                        AccountAuthenticationForm { showsAuthentication = false }
                    }
                    if backend.user != nil && !backend.requiresReauthentication {
                        Button("取消更换账号") { showsAuthentication = false }
                            .font(.footnote)
                            .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.accentText : ChatTheme.accent)
                    }
                }
                if backend.user != nil {
                    profileCard
                    sessionCard
                    quotaCard
                    membershipCard
                    inviteCard
                    ledgerCard
                }
                localOnlyCard
                if backend.isTestMode {
                    Text("当前为界面预览模式，账户数据仅供展示。")
                        .font(.caption2).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                } else if backend.user != nil {
                    logoutButton
                }
            }
            .padding(16)
        }
        .background((AmoreThemed.isActive ? Color.clear : ChatTheme.settingsBackground).ignoresSafeArea())
        .amorePinkSecondaryPage()
        .sheet(isPresented: $showsAvatarEditor) {
            AvatarSetupView()
        }
        .sheet(isPresented: $showsNetworkVerification) {
            BackendCDNVerificationView { Task { await backend.retryConnection() } }
        }
        .sheet(isPresented: $showsMembership) { MembershipView() }
        .task {
            guard !backend.isTestMode else { return }
            await backend.refreshUser()
            await backend.loadLedger()
        }
        .confirmationDialog("退出账户？", isPresented: $showsLogout, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) { backend.logout() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("退出后需要重新输入账号密码；本机会话仍保留。")
        }
    }

    private var sessionCard: some View {
        accountCard {
            VStack(alignment: .leading, spacing: 10) {
                Label(backend.canUseServer ? "云端会话已连接" : "本机账户资料",
                      systemImage: backend.canUseServer ? "checkmark.shield" : "iphone")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
                if let notice = backend.sessionNotice {
                    Text(notice).font(.footnote).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                }
                if !backend.canUseServer {
                    Text("已显示的额度和邀请信息是上次成功连接时的数据；本机聊天、导入和自有 API 不受影响。")
                        .font(.caption).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                    Button("重新连接云端") { Task { await backend.retryConnection() } }
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.accentText : ChatTheme.accent)
                        .disabled(backend.doingNetworkWork)
                    Button("打开网络安全验证") { showsNetworkVerification = true }
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.accentText : ChatTheme.accent)
                }
                if !backend.requiresReauthentication {
                    Button("更换账号 / 重新登录") { showsAuthentication = true }
                        .font(.footnote)
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.accentText : ChatTheme.accent)
                        .disabled(backend.doingNetworkWork)
                }
            }
        }
    }

    private var profileCard: some View {
        accountCard {
            Button {
                showsAvatarEditor = true
            } label: {
                HStack(spacing: 13) {
                    LocalAvatarView(size: 44)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(backend.user?.username ?? "AmoreChat 账户")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
                        Text("头像仅保存在本机")
                            .font(.caption).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                    }
                    Spacer(minLength: 0)
                    Label("更换头像", systemImage: "chevron.forward")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.accentText : ChatTheme.accent)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("更换头像")
            .accessibilityIdentifier("account.editAvatar")
        }
    }

    private var membershipCard: some View {
        accountCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("会员", systemImage: "crown")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
                    Spacer()
                    Button("会员与充值") { showsMembership = true }
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.accentText : ChatTheme.accent)
                }
                if let plan = backend.user?.membershipPlan,
                   let raw = backend.user?.membershipExpiresAt, !raw.isEmpty {
                    Text(plan).font(.body.weight(.semibold))
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
                    Text("到期：" + beijingTime(raw)).font(.caption).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                } else {
                    Text("未开通按时间会员；可按天/周/月购买，或购买按量 Token 套餐。")
                        .font(.caption).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                }
            }
        }
    }

    private func beijingTime(_ value: String) -> String {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        let normalized = value.replacingOccurrences(of: #"(\.\d{3})\d+"#, with: "$1", options: .regularExpression)
        guard let date = fractional.date(from: normalized) ?? plain.date(from: normalized) else { return value }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }

    private var quotaCard: some View {
        accountCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Token 额度").font(.footnote).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                        Text(backend.user.map { BackendAuthStore.tokenText($0.tokenBalance) } ?? "—")
                            .font(.system(size: 34, weight: .semibold, design: .rounded))
                            .minimumScaleFactor(0.7)
                            .lineLimit(1)
                            .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
                        Text("可用于 AmoreChat 模型对话。")
                            .font(.caption2).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                    }
                    Spacer(minLength: 0)
                    Button {
                        Task {
                            await backend.refreshUser()
                            await backend.loadLedger()
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.accentText : ChatTheme.text)
                            .frame(width: 38, height: 38)
                            .background(AmoreThemed.isActive ? (AmoreYujie.isActive ? AmoreYujie.iconWine : AmorePink.iconPink) : ChatTheme.raised, in: Circle())
                            .overlay {
                                Circle().strokeBorder(AmoreThemed.isActive ? AmoreThemed.dash : Color.clear,
                                                      style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                            }
                    }
                    .buttonStyle(.plain)
                    .disabled(backend.doingNetworkWork || backend.isTestMode)
                    .accessibilityLabel("刷新额度")
                    .accessibilityIdentifier("account.refreshTokens")
                }
                if let config = backend.publicConfig {
                    Divider().overlay(AmoreThemed.isActive ? AmoreThemed.dash.opacity(0.7) : ChatTheme.line)
                    HStack(spacing: 18) {
                        Label("注册 \(BackendAuthStore.compactTokenText(config.signupTokenBonus))",
                              systemImage: "gift")
                        Label("邀请 \(BackendAuthStore.compactTokenText(config.inviteTokenBonus))",
                              systemImage: "person.badge.plus")
                    }
                    .font(.caption2).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                }
            }
        }
    }

    private var inviteCard: some View {
        accountCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("我的邀请").font(.footnote).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                HStack(spacing: 8) {
                    Text(backend.user?.inviteCode ?? "—")
                        .font(.system(size: 20, weight: .semibold, design: .monospaced))
                        .tracking(1.2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
                    Spacer(minLength: 8)
                    Button {
                        UIPasteboard.general.string = backend.user?.inviteCode
                    } label: {
                        Label("复制", systemImage: "doc.on.doc")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.accentText : ChatTheme.accent)
                    .disabled(backend.user?.inviteCode == nil)
                    .accessibilityIdentifier("account.copyInvite")
                }
                Text("成功邀请 \(backend.user?.inviteCount ?? 0) 人；每成功邀请一人，即可获得相应的 Token 奖励。")
                    .font(.caption2).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
            }
        }
    }

    private var localOnlyCard: some View {
        accountCard {
            VStack(alignment: .leading, spacing: 9) {
                Text("聊天记录与附件").font(.footnote).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                Label {
                    Text("会话、文件和照片只保存在本机")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
                } icon: {
                    Image(systemName: "lock.iphone").foregroundStyle(AmoreThemed.isActive ? AmoreThemed.accentText : ChatTheme.accent)
                }
                Text("聊天资料由你在本机管理；账户页提供额度和邀请信息。")
                    .font(.caption2).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                Text("导入或清除请在「数据管理」操作，导出的文件由你自行保存。")
                    .font(.caption2).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
            }
        }
    }

    private var ledgerCard: some View {
        accountCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("额度变动").font(.footnote).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                if let ledger = backend.ledger, !ledger.items.isEmpty {
                    ForEach(ledger.items.prefix(8)) { entry in
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ledgerReason(entry.reason)).font(.caption)
                                    .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
                                Text(entry.createdAt.prefix(10)).font(.caption2)
                                    .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                            }
                            Spacer()
                            Text((entry.delta >= 0 ? "+" : "") + BackendAuthStore.tokenText(entry.delta))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(entry.delta >= 0
                                    ? (AmoreThemed.isActive ? AmoreThemed.accentText : Color.green)
                                    : (AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted))
                        }
                    }
                } else {
                    Text(backend.ledgerError == nil ? "暂无额度变动记录。" : "暂时无法获取额度记录，请稍后刷新。")
                        .font(.caption2)
                        .foregroundStyle(backend.ledgerError == nil
                            ? (AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted) : Color.red)
                }
            }
        }
    }

    private var logoutButton: some View {
        Button(role: .destructive) {
            showsLogout = true
        } label: {
            Text("退出登录")
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(.red)
                .background(AmoreThemed.isActive ? AmoreThemed.card.opacity(0.96) : ChatTheme.surface,
                            in: RoundedRectangle(cornerRadius: 14))
                .overlay {
                    RoundedRectangle(cornerRadius: 14)
                        .strokeBorder(AmoreThemed.isActive ? AmoreThemed.dash : Color.clear,
                                      style: StrokeStyle(lineWidth: 1.5, dash: [7, 5]))
                }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("account.logout")
    }

    private func accountCard<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AmoreThemed.isActive ? AmoreThemed.card.opacity(0.96) : ChatTheme.surface,
                        in: RoundedRectangle(cornerRadius: 21, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 21, style: .continuous)
                    .strokeBorder(AmoreThemed.isActive ? AmoreThemed.dash : ChatTheme.line.opacity(0.5),
                                  style: StrokeStyle(lineWidth: AmoreThemed.isActive ? 1.5 : 0.6,
                                                     dash: AmoreThemed.isActive ? [7, 5] : []))
                    .allowsHitTesting(false)
            }
    }

    private func ledgerReason(_ reason: String) -> String {
        switch reason {
        case "SIGNUP_BONUS": return "注册赠送"
        case "INVITE_BONUS": return "邀请奖励"
        case "AI_USAGE": return "模型用量"
        case "ADMIN_ADJUST": return "额度调整"
        default: return "额度变动"
        }
    }
}
