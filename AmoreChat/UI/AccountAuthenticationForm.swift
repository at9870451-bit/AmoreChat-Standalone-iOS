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
            Text("无需登录即可使用本机聊天、导入和自有 API。登录用于服务器模型、额度和提交反馈。")
                .font(.footnote).foregroundStyle(ChatTheme.muted)
            Picker("账户操作", selection: $registering) {
                Text("登录").tag(false)
                Text("注册").tag(true)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("account.auth.mode")
            .disabled(account.doingNetworkWork)
            VStack(alignment: .leading, spacing: 6) {
                Text("账号").font(.caption).foregroundStyle(ChatTheme.muted)
                TextField("账号", text: $username)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .textContentType(.username).keyboardType(.asciiCapable)
                    .focused($focused, equals: .username).submitLabel(.next)
                    .onSubmit { focused = .password }
                    .accessibilityIdentifier("account.auth.username")
                Divider()
                Text("密码").font(.caption).foregroundStyle(ChatTheme.muted)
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
                    }
                    .buttonStyle(.plain).accessibilityLabel(showsPassword ? "隐藏密码" : "显示密码")
                    .accessibilityIdentifier("account.auth.password.toggle")
                }
                if registering {
                    Divider()
                    Text("邀请码").font(.caption).foregroundStyle(ChatTheme.muted)
                    TextField("有效邀请码", text: $inviteCode)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                        .focused($focused, equals: .invite).submitLabel(.go)
                        .onSubmit { submit() }
                        .accessibilityIdentifier("account.auth.invite")
                    Text("注册需要有效邀请码。").font(.caption).foregroundStyle(ChatTheme.muted)
                }
            }
            .textFieldStyle(.roundedBorder)
            .disabled(account.doingNetworkWork)
            if let error = account.errorText, !error.isEmpty {
                Text(error).font(.footnote).foregroundStyle(.red)
                    .accessibilityIdentifier("account.auth.error")
            }
            Button(action: submit) {
                HStack {
                    if account.doingNetworkWork { ProgressView() }
                    Text(account.doingNetworkWork ? "请稍候…" : (registering ? "注册并登录" : "登录"))
                }
                .frame(maxWidth: .infinity, minHeight: 38)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!canSubmit || account.doingNetworkWork)
            .accessibilityIdentifier("account.auth.submit")
            Button("打开网络安全验证") { focused = nil; showsVerification = true }
                .font(.footnote).disabled(account.doingNetworkWork)
                .accessibilityIdentifier("account.auth.networkVerification")
            Text("登录状态安全保存在本机；网络或 CDN 暂时异常不会阻止打开本机聊天。密码不会保存。")
                .font(.caption2).foregroundStyle(ChatTheme.muted)
        }
        .onChange(of: registering) { _, _ in
            password = ""; inviteCode = ""; showsPassword = false; account.clearSignInError()
        }
        .onDisappear { password = ""; inviteCode = "" }
        .sheet(isPresented: $showsVerification) {
            BackendCDNVerificationView {
                account.clearSignInError()
                Task { await account.retryConnection() }
            }
        }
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
