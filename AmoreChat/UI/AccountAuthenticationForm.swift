import SwiftUI

/// Optional account actions, embedded in Settings → Account Management.
/// No password survives this view or enters session persistence.
@MainActor struct AccountAuthenticationForm: View {
    @Environment(BackendAuthStore.self) private var account
    let onAuthenticated: () -> Void
    @State private var registering = false
    @State private var username = ""
    @State private var password = ""
    @State private var inviteCode = ""
    @State private var showsPassword = false
    @State private var showsVerification = false
    @FocusState private var focused: Field?
    private enum Field { case username, password, invite }

    private var canSubmit: Bool {
        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (3...32).contains(name.count), password.count >= 8 else { return false }
        if registering {
            return name.unicodeScalars.allSatisfy {
                (65...90).contains($0.value) || (97...122).contains($0.value)
                    || (48...57).contains($0.value) || $0.value == 95
            } && password.utf8.count <= 72 && inviteCode.trimmingCharacters(in: .whitespacesAndNewlines).count >= 6
        }
        return true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(registering ? "注册 AmoreChat 账号" : "登录 AmoreChat 账号")
                .font(.headline)
                .foregroundStyle(AmorePink.isActive ? AmorePink.text : ChatTheme.text)
            Text("无需登录即可使用本机聊天、导入和自有 API。登录用于服务器模型、额度和提交反馈。")
                .font(.footnote).foregroundStyle(AmorePink.isActive ? AmorePink.muted : ChatTheme.muted)
            if AmorePink.isActive {
                HStack(spacing: 4) {
                    authModeButton(title: "登录", isRegistering: false)
                    authModeButton(title: "注册", isRegistering: true)
                }
                .padding(4)
                .background(AmorePink.sheetBackground, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(AmorePink.dash,
                                           style: StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
                }
                .accessibilityIdentifier("account.auth.mode")
                .disabled(account.doingNetworkWork)
            } else {
                Picker("账户操作", selection: $registering) {
                    Text("登录").tag(false)
                    Text("注册").tag(true)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("account.auth.mode")
                .disabled(account.doingNetworkWork)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("账号").font(.caption).foregroundStyle(AmorePink.isActive ? AmorePink.muted : ChatTheme.muted)
                TextField("账号", text: $username)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .textContentType(.username).keyboardType(.asciiCapable)
                    .focused($focused, equals: .username).submitLabel(.next)
                    .onSubmit { focused = .password }
                    .accessibilityIdentifier("account.auth.username")
                    .accountAuthFieldBox()
                Divider().overlay(AmorePink.isActive ? AmorePink.dash.opacity(0.6) : Color.clear)
                Text("密码").font(.caption).foregroundStyle(AmorePink.isActive ? AmorePink.muted : ChatTheme.muted)
                HStack {
                    Group {
                        if showsPassword { TextField("至少 8 位", text: $password) }
                        else { SecureField("至少 8 位", text: $password) }
                    }
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .textContentType(registering ? .newPassword : .password)
                    .focused($focused, equals: .password)
                    .submitLabel(registering ? .next : .go)
                    .onSubmit { if registering { focused = .invite } else { submit() } }
                    .accessibilityIdentifier("account.auth.password")
                    Button { showsPassword.toggle() } label: {
                        Image(systemName: showsPassword ? "eye" : "eye.slash").frame(minWidth: 44, minHeight: 44)
                            .foregroundStyle(AmorePink.isActive ? AmorePink.accentText : ChatTheme.muted)
                    }
                    .buttonStyle(.plain).accessibilityLabel(showsPassword ? "隐藏密码" : "显示密码")
                    .accessibilityIdentifier("account.auth.password.toggle")
                }
                .accountAuthFieldBox()
                if registering {
                    Divider().overlay(AmorePink.isActive ? AmorePink.dash.opacity(0.6) : Color.clear)
                    Text("邀请码").font(.caption).foregroundStyle(AmorePink.isActive ? AmorePink.muted : ChatTheme.muted)
                    TextField("有效邀请码", text: $inviteCode)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                        .focused($focused, equals: .invite).submitLabel(.go)
                        .onSubmit { submit() }
                        .accessibilityIdentifier("account.auth.invite")
                        .accountAuthFieldBox()
                    Text("注册需要有效邀请码。").font(.caption).foregroundStyle(AmorePink.isActive ? AmorePink.muted : ChatTheme.muted)
                }
            }
            .accountAuthFieldStyle()
            .amorePinkTint()
            .disabled(account.doingNetworkWork)
            if let error = account.errorText, !error.isEmpty {
                Text(error).font(.footnote).foregroundStyle(.red)
                    .accessibilityIdentifier("account.auth.error")
            }
            Button(action: submit) {
                HStack {
                    if account.doingNetworkWork { ProgressView().tint(.white) }
                    Text(account.doingNetworkWork ? "请稍候…" : (registering ? "注册并登录" : "登录"))
                }
                .frame(maxWidth: .infinity, minHeight: 38)
                .foregroundStyle(submitForeground)
                .background(submitBackground,
                            in: RoundedRectangle(cornerRadius: AmorePink.isActive ? 20 : 0,
                                                 style: .continuous))
            }
            .accountAuthSubmitStyle()
            .disabled(!canSubmit || account.doingNetworkWork)
            .accessibilityIdentifier("account.auth.submit")
            Button("打开网络安全验证") { focused = nil; showsVerification = true }
                .font(.footnote)
                .foregroundStyle(AmorePink.isActive ? AmorePink.accentText : ChatTheme.accent)
                .disabled(account.doingNetworkWork)
                .accessibilityIdentifier("account.auth.networkVerification")
            Text("登录状态安全保存在本机；网络或 CDN 暂时异常不会阻止打开本机聊天。密码不会保存。")
                .font(.caption2).foregroundStyle(AmorePink.isActive ? AmorePink.muted : ChatTheme.muted)
        }
        .onChange(of: registering) { _, _ in
            password = ""; inviteCode = ""; showsPassword = false; account.clearSignInError()
        }
        .onDisappear { password = ""; inviteCode = "" }
        .amorePinkTint()
        .sheet(isPresented: $showsVerification) {
            BackendCDNVerificationView {
                account.clearSignInError()
                Task { await account.retryConnection() }
            }
        }
    }

    /// 粉主题登录/注册切换胶囊：选中主粉底白字，未选透明底深字。
    private func authModeButton(title: String, isRegistering: Bool) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { registering = isRegistering }
        } label: {
            Text(title)
                .font(.subheadline.weight(registering == isRegistering ? .semibold : .regular))
                .foregroundStyle(registering == isRegistering ? Color.white : AmorePink.muted)
                .frame(maxWidth: .infinity, minHeight: 34)
                .background(registering == isRegistering ? AmorePink.primary : Color.clear,
                            in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(registering == isRegistering ? .isSelected : [])
    }

    private var submitDisabled: Bool { !canSubmit || account.doingNetworkWork }

    /// 粉时禁用态用粉灰底 + 强调粉字（系统 plain 样式不灰化自绘配色，字保持可读）；
    /// 非粉时交回 borderedProminent 自身配色（白字 + 透明底）。
    private var submitForeground: Color {
        guard AmorePink.isActive else { return .white }
        return submitDisabled ? AmorePink.accentText : .white
    }

    private var submitBackground: Color {
        guard AmorePink.isActive else { return .clear }
        return submitDisabled ? AmorePink.dash.opacity(0.4) : AmorePink.primary
    }

    private func submit() {
        guard canSubmit, !account.doingNetworkWork else { return }
        focused = nil
        Task { @MainActor in
            if registering { await account.register(username: username, password: password, inviteCode: inviteCode) }
            else { await account.login(username: username, password: password) }
            if account.canUseServer && account.errorText == nil {
                password = ""; inviteCode = ""; onAuthenticated()
            }
        }
    }
}


/// 粉主题表单样式：输入白底粉虚线边深字、提交自绘粉底；
/// 非粉主题一律原样（roundedBorder / borderedProminent）。
private extension View {
    @ViewBuilder
    func accountAuthFieldStyle() -> some View {
        if AmorePink.isActive { textFieldStyle(.plain) } else { textFieldStyle(.roundedBorder) }
    }

    @ViewBuilder
    func accountAuthFieldBox() -> some View {
        if AmorePink.isActive {
            foregroundStyle(AmorePink.text)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(AmorePink.fieldBackground,
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(AmorePink.dash,
                                      style: StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
                }
        } else { self }
    }

    @ViewBuilder
    func accountAuthSubmitStyle() -> some View {
        if AmorePink.isActive { buttonStyle(.plain) } else { buttonStyle(.borderedProminent) }
    }
}
