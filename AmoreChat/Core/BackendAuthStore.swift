import Foundation
import Observation

@MainActor
@Observable
final class BackendAuthStore {
    enum Phase: Equatable {
        case checking
        case signedOut
        case signedIn
    }

    private(set) var phase: Phase = .checking
    private(set) var user: BackendUser?
    private(set) var publicConfig: BackendPublicConfig?
    private(set) var ledger: BackendLedgerPage?
    private(set) var serverModels: [BackendServerModel] = []
    private(set) var serverModelsError: String?
    private(set) var doingNetworkWork = false
    private(set) var errorText: String?
    private(set) var ledgerError: String?
    private(set) var isTestMode = false
    enum AuthStatus: Equatable {
        case signedOut, validating, online, offline, renewalRequired
    }
    private(set) var authStatus: AuthStatus = .signedOut
    @ObservationIgnored private let client: BackendClient
    @ObservationIgnored private let persistence: any AuthSessionPersistence
    private var credentials: AuthSessionCredentials?
    @ObservationIgnored private var generation: UInt64 = 0
    private(set) var sessionRevision: UInt64 = 0
    @ObservationIgnored private var refreshTask: Task<BackendAuthResponse, Error>?
    @ObservationIgnored private var refreshID: UUID?
    @ObservationIgnored private var expiryTask: Task<Void, Never>?
    @ObservationIgnored private var verifiedAt = Date()
    @ObservationIgnored private var publicConfigUpdatedAt: Date?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var forcedSignedOut = false
    @ObservationIgnored private var foregroundActive = true

    /// Pause autonomous renewal while suspended. Never cancel a rotating POST
    /// already in flight: its response must still be safely committed or rejected.
    func setForegroundActive(_ active: Bool) {
        guard foregroundActive != active else { return }
        foregroundActive = active
        if active {
            if started { scheduleRenewal() }
        } else {
            expiryTask?.cancel()
            expiryTask = nil
        }
    }

    init(client: BackendClient = BackendClient(), persistence: (any AuthSessionPersistence)? = nil) {
        self.client = client
        self.persistence = persistence ?? DeviceAuthSessionPersistence()
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--signed-out-ui-test") {
            forcedSignedOut = true
            phase = .signedOut
            return
        }
        if arguments.contains("--isolated-ui-test") || arguments.contains("--ui-test-bypass-auth") {
            isTestMode = true
            phase = .signedIn
            user = BackendUser(id: 1, username: "uitest", role: "USER",
                               tokenBalance: 5_000_000, inviteCode: "UITEST0001",
                               inviteCount: 0, enabled: true,
                               createdAt: nil, lastLoginAt: nil)
            publicConfig = BackendPublicConfig(signupTokenBonus: 5_000_000,
                                               inviteTokenBonus: 5_000_000,
                                               maxUploadBytes: 25 * 1024 * 1024,
                                               maxImageBytes: 10 * 1024 * 1024,
                                               maxHistoryMessages: 2000,
                                               maxHistoryChars: 2_000_000,
                                               maxConversations: 200,
                                               adEnabled: false, adTitle: "", adLink: "",
                                               adImageUrl: "")
        }
        #endif
    }

    /// Local entry only; never use this as proof that a server request is authorized.
    var isSignedIn: Bool { phase == .signedIn }
    var canUseServer: Bool {
        authStatus == .online && credentials?.requiresRenewal != true &&
        credentials != nil &&
        (credentials?.expiresAt.map { $0 > Date() } ?? false)
    }
    var currentAccessToken: String? { canUseServer ? credentials?.accessToken : nil }
    var isOfflineSession: Bool { isSignedIn && !canUseServer }
    var serverSessionUnavailable: Bool { !canUseServer }
    var requiresReauthentication: Bool {
        if authStatus == .renewalRequired || credentials?.requiresRenewal == true { return true }
        // refresh 结果未确认（pending）时绝不重放旧 refreshToken；access 还有效
        // 就继续用，过期后才要求重新登录（账号资料仍保留，不判死清号）。
        guard credentials?.refreshPending == true else { return false }
        return !(credentials?.expiresAt.map { $0 > Date() } ?? false)
    }
    var sessionNotice: String? { serverSessionMessage }
    var serverSessionMessage: String? {
        guard !canUseServer else { return nil }
        switch authStatus {
        case .signedOut: return nil
        case .validating: return "正在确认云端会话，本机内容可正常使用。"
        case .renewalRequired: return "请重新登录以恢复云端服务；本机聊天和资料仍保留。"
        case .offline: return errorText ?? "暂时无法连接云端，本机聊天和资料仍可使用。"
        case .online: return "云端凭据正在续期，本机内容仍可使用。"
        }
    }
    var displayUsername: String { user?.username ?? "" }

    /// Identity binding, not a cached bearer. Every server chat asks this store
    /// for a currently usable token, so a recreated SwiftUI view cannot leave
    /// an obsolete access token captured in a model adapter.
    var chatAuthorization: ServerChatAuthorization? {
        guard let user, isSignedIn else { return nil }
        let identity = ServerChatIdentity(userID: user.id, generation: generation)
        return ServerChatAuthorization(identity: identity,
            accessToken: { [weak self] in
                guard let self else { throw CancellationError() }
                return try await self.chatAccessToken(for: identity)
            }, recoverAfterRejection: { [weak self] rejected in
                guard let self else { throw CancellationError() }
                return try await self.recoverChatToken(rejected, for: identity)
            })
    }

    private func requireChatIdentity(_ identity: ServerChatIdentity) throws {
        guard identity.generation == generation, user?.id == identity.userID, isSignedIn,
              credentials?.userID == nil || credentials?.userID == identity.userID else { throw CancellationError() }
    }

    private func chatAccessToken(for identity: ServerChatIdentity) async throws -> String {
        try requireChatIdentity(identity)
        do {
            let token = try await tokenForRequest()
            try Task.checkCancellation()
            try requireChatIdentity(identity)
            guard !requiresReauthentication, credentials?.accessToken == token else {
                throw ChatHTTPFailure.serverUnauthorized
            }
            // After an offline restore a /me read validates credentials, not just
            // the cached profile. Never treat local metadata as authorization.
            if authStatus != .online {
                let (profile, verifiedToken) = try await authorized { try await self.client.me(token: $0) }
                try Task.checkCancellation()
                try requireChatIdentity(identity)
                guard profile.id == identity.userID, profile.enabled else {
                    requireRenewal(); throw ChatHTTPFailure.accessDenied
                }
                user = profile; verifiedAt = Date(); markOnline(); persistSnapshot()
                return verifiedToken
            }
            return token
        } catch {
            try requireChatIdentity(identity)
            handleReadFailure(error, epoch: identity.generation)
            throw chatFailure(error)
        }
    }

    private func recoverChatToken(_ rejected: String, for identity: ServerChatIdentity) async throws -> String {
        try requireChatIdentity(identity)
        do {
            let token = try await renewedToken(rejected: rejected)
            try Task.checkCancellation()
            try requireChatIdentity(identity)
            return token
        } catch {
            try requireChatIdentity(identity)
            handleReadFailure(error, epoch: identity.generation)
            throw chatFailure(error)
        }
    }

    private func chatFailure(_ error: Error) -> Error {
        guard let backend = error as? BackendError else { return error }
        if backend.isUnauthorized || backend.isRefreshRejected || backendIsRenewalRequired(backend) {
            return ChatHTTPFailure.serverUnauthorized
        }
        if backend.isAccountDisabled { return ChatHTTPFailure.accessDenied }
        if case .gatewayChallenge = backend { return ChatHTTPFailure.gatewayVerification }
        return backend
    }

    private func backendIsRenewalRequired(_ error: BackendError) -> Bool {
        if case .sessionUnavailable = error { return true }
        return false
    }

    func start() async {
        guard !isTestMode, !forcedSignedOut, !started else { return }
        started = true
        errorText = nil
        let epoch = generation
        do {
            credentials = try persistence.loadCredentials()
            if let stored = credentials, let snapshot = try persistence.loadSnapshot(),
               stored.userID == snapshot.user.id, snapshot.user.enabled {
                user = snapshot.user
                publicConfig = snapshot.publicConfig
                publicConfigUpdatedAt = snapshot.publicConfig == nil ? nil : snapshot.verifiedAt
                serverModels = snapshot.models
                verifiedAt = snapshot.verifiedAt
                phase = .signedIn
            } else {
                // 有凭据就是已登录：快照缺失/对不上只影响资料展示，绝不把账号打回未登录。
                phase = credentials == nil ? .signedOut : .signedIn
            }
        } catch {
            // Locked Keychain or unreadable cache never destroys saved credentials,
            // and must not present as signed out: keep checking and retry shortly.
            phase = .checking
            authStatus = .offline
            errorText = "暂时无法读取本机登录状态，正在自动重试。"
            scheduleAuthRetry()
        }
        guard generation == epoch else { return }
        guard credentials != nil else {
            phase = .signedOut
            authStatus = .signedOut
            Task { [weak self] in
                guard let self, self.foregroundActive, self.generation == epoch else { return }
                await self.loadPublicConfig()
            }
            return
        }
        authStatus = credentials?.requiresRenewal == true ? .renewalRequired : .validating
        // Verified local identity is restored synchronously above, before any network await.
        Task { [weak self] in
            guard let self, self.foregroundActive, self.generation == epoch else { return }
            await self.refreshUser()
            guard self.foregroundActive, self.generation == epoch else { return }
            await self.loadPublicConfig()
            guard self.foregroundActive, self.generation == epoch else { return }
            await self.loadServerModels()
        }
    }

    /// 后台自主模式冷启动：只从 Keychain/快照恢复登录态（不启动前台任务），
    /// 返回可续期的聊天鉴权；未登录或需重登返回 nil，打开 App 后补跑。
    func prepareBackgroundChatAuthorization() async -> ServerChatAuthorization? {
        guard !isTestMode, !forcedSignedOut else { return nil }
        if credentials == nil {
            do {
                credentials = try persistence.loadCredentials()
                if let stored = credentials, let snapshot = try persistence.loadSnapshot(),
                   stored.userID == snapshot.user.id, snapshot.user.enabled {
                    user = snapshot.user
                    serverModels = snapshot.models
                    phase = .signedIn
                }
            } catch {
                return nil // 锁屏 Keychain 不可读等：等打开 App
            }
        }
        guard credentials != nil, user != nil, !requiresReauthentication else { return nil }
        phase = .signedIn
        if authStatus == .signedOut { authStatus = .validating }
        return chatAuthorization
    }

    func clearSignInError() {
        guard !doingNetworkWork else { return }
        errorText = nil
    }

    func retryConnection() async {
        guard !isTestMode else { return }
        if credentials == nil {
            started = false
            await start()
        } else {
            await refreshUser()
            await loadPublicConfig()
            await loadServerModels()
        }
    }

    func login(username: String, password: String) async {
        guard !isTestMode, !doingNetworkWork else { return }
        beginNewGeneration()
        let epoch = generation
        errorText = nil
        doingNetworkWork = true
        defer { if generation == epoch { doingNetworkWork = false } }
        do {
            // Password is request-scoped only. No caching, retry queue, cookie or disk storage.
            let response = try await client.login(username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                                                  password: password)
            guard generation == epoch else { revokeLate(response); return }
            try completeAuthentication(response)
            Task { [weak self] in
                guard let self, self.foregroundActive, self.generation == epoch else { return }
                await self.loadPublicConfig()
                guard self.foregroundActive, self.generation == epoch else { return }
                await self.loadServerModels()
            }
        } catch {
            guard generation == epoch else { return }
            errorText = userMessage(error)
        }
    }

    func register(username: String, password: String, inviteCode: String) async {
        guard !isTestMode, !doingNetworkWork else { return }
        beginNewGeneration()
        let epoch = generation
        errorText = nil
        doingNetworkWork = true
        defer { if generation == epoch { doingNetworkWork = false } }
        do {
            let response = try await registerWithRecovery(
                username.trimmingCharacters(in: .whitespacesAndNewlines), password: password,
                inviteCode: inviteCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased())
            guard generation == epoch else { revokeLate(response); return }
            try completeAuthentication(response)
            Task { [weak self] in
                guard let self, self.foregroundActive, self.generation == epoch else { return }
                await self.loadPublicConfig()
                guard self.foregroundActive, self.generation == epoch else { return }
                await self.loadServerModels()
            }
        } catch {
            guard generation == epoch else { return }
            errorText = userMessage(error)
        }
    }


    /// Registration is idempotent by username. If the response is lost after the
    /// account was created, retry once and fall back to login instead of surfacing
    /// a false "registration failed".
    private func registerWithRecovery(_ username: String, password: String,
                                      inviteCode: String) async throws -> BackendAuthResponse {
        do {
            return try await client.register(username: username, password: password, inviteCode: inviteCode)
        } catch let error as BackendError {
            if case .http(409, "USERNAME_TAKEN", _) = error {
                return try await client.login(username: username, password: password)
            }
            guard case .network = error else { throw error }
            try await Task.sleep(for: .milliseconds(800))
            do {
                return try await client.register(username: username, password: password, inviteCode: inviteCode)
            } catch let second as BackendError {
                if case .http(409, "USERNAME_TAKEN", _) = second {
                    return try await client.login(username: username, password: password)
                }
                throw second
            }
        }
    }

    private func completeAuthentication(_ response: BackendAuthResponse) throws {
        guard !response.token.isEmpty, response.token.utf8.count <= 32_768,
              response.expiresInSeconds > 0, response.user.enabled,
              response.refreshToken.map({ !$0.isEmpty && $0.utf8.count <= 4096 }) ?? true else {
            throw BackendError.invalidResponse
        }
        let saved = AuthSessionCredentials(accessToken: response.token, refreshToken: response.refreshToken,
            expiresAt: Date().addingTimeInterval(TimeInterval(min(response.expiresInSeconds, 31_536_000))),
            userID: response.user.id, origin: DeviceAuthSessionPersistence.origin)
        try persistence.saveCredentials(saved)
        if user?.id != response.user.id {
            publicConfig = nil
            ledger = nil
            ledgerError = nil
            serverModels = []
        }
        credentials = saved
        user = response.user
        verifiedAt = Date()
        phase = .signedIn
        authStatus = .online
        serverModelsError = nil
        errorText = nil
        persistSnapshot()
        scheduleRenewal()
    }

    func logout() {
        let token = credentials?.accessToken
        beginNewGeneration()
        persistence.clear()
        credentials = nil
        user = nil
        publicConfig = nil
        ledger = nil
        ledgerError = nil
        serverModels = []
        serverModelsError = nil
        phase = .signedOut
        authStatus = .signedOut
        errorText = nil
        doingNetworkWork = false
        started = true
        // Exactly one best-effort revoke, no refresh/retry of this mutation.
        if let token { Task { [client] in try? await client.logout(token: token) } }
    }

    private func beginNewGeneration() {
        generation &+= 1
        sessionRevision &+= 1
        // Do not cancel a rotating POST: it may already have consumed the old token.
        // Its eventual response is discarded (and revoked), never installed in the new account.
        refreshTask = nil
        refreshID = nil
        expiryTask?.cancel()
        expiryTask = nil
    }

    private func revokeLate(_ response: BackendAuthResponse) {
        Task { [client] in try? await client.logout(token: response.token) }
    }

    private func persistSnapshot() {
        guard let user, credentials?.userID == user.id else { return }
        try? persistence.saveSnapshot(AuthSessionSnapshot(user: user, publicConfig: publicConfig,
            models: serverModels, verifiedAt: verifiedAt, origin: DeviceAuthSessionPersistence.origin))
    }

    private func scheduleRenewal() {
        expiryTask?.cancel()
        guard foregroundActive, let expiry = credentials?.expiresAt,
              credentials?.requiresRenewal != true else { return }
        let epoch = generation
        let token = credentials?.accessToken
        // Extremely short/malformed lifetimes must not create a one-second rotate loop.
        let remaining = expiry.timeIntervalSinceNow
        let delay = max(5, remaining - min(45, max(0, remaining / 2)))
        expiryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, self.foregroundActive, self.generation == epoch,
                  self.credentials?.accessToken == token else { return }
            await self.refreshUser()
        }
    }

    private func renewedToken(rejected: String? = nil) async throws -> String {
        if let task = refreshTask, let id = refreshID {
            return try await finishRefresh(task, id: id, epoch: generation)
        }
        guard var saved = credentials else { throw BackendError.unauthorized }
        if let rejected, rejected != saved.accessToken { return saved.accessToken }
        guard !saved.requiresRenewal else { throw BackendError.sessionUnavailable }
        if saved.refreshPending {
            // 上次 refresh 结果未确认：旧 refreshToken 可能已被消费，绝不重放。
            if rejected == nil, let expiry = saved.expiresAt, expiry.timeIntervalSinceNow > 45 {
                return saved.accessToken
            }
            if rejected != nil { requireRenewal() }
            throw BackendError.sessionUnavailable
        }
        guard let refresh = saved.refreshToken, !refresh.isEmpty else {
            requireRenewal()
            throw BackendError.unauthorized
        }
        let epoch = generation
        let id = UUID()
        // Crash/timeout safety: never replay an old refresh token after an uncertain rotate.
        saved.refreshPending = true
        try persistence.saveCredentials(saved)
        credentials = saved
        authStatus = .validating
        let task = Task { [client] in try await client.refresh(refreshToken: refresh) }
        refreshTask = task
        refreshID = id
        return try await finishRefresh(task, id: id, epoch: epoch)
    }

    private func finishRefresh(_ task: Task<BackendAuthResponse, Error>, id: UUID, epoch: UInt64) async throws -> String {
        do {
            let response = try await task.value
            guard generation == epoch else {
                revokeLate(response)
                throw CancellationError()
            }
            if refreshID != id {
                guard let saved = credentials, !saved.requiresRenewal, !saved.refreshPending,
                      saved.accessToken == response.token else { throw BackendError.sessionUnavailable }
                return saved.accessToken
            }
            refreshTask = nil
            refreshID = nil
            guard credentials?.userID == nil || credentials?.userID == response.user.id else {
                revokeLate(response)
                requireRenewal()
                throw BackendError.invalidResponse
            }
            do { try completeAuthentication(response) }
            catch {
                // New token could not be committed. Old token is already spent; never retry it.
                revokeLate(response)
                requireRenewal()
                throw error
            }
            return response.token
        } catch {
            guard generation == epoch else { throw CancellationError() }
            if refreshID == id {
                refreshTask = nil
                refreshID = nil
                if let backend = error as? BackendError, backend.isUnauthorized || backend.isRefreshRejected || backend.isAccountDisabled {
                    requireRenewal()
                } else if let backend = error as? BackendError, Self.refreshDefinitelyNotConsumed(backend) {
                    // 网关拦截/限流/明确 4xx：请求未被后端消费，可清 pending 下次再续期。
                    if var saved = credentials {
                        saved.refreshPending = false
                        credentials = saved
                        try? persistence.saveCredentials(saved)
                    }
                    authStatus = .offline
                    errorText = "云端续期暂时失败，账号已保留，正在自动重试。"
                    scheduleAuthRetry()
                } else {
                    // 网络/5xx/响应不可识别：refresh 可能已被消费只是响应丢失。
                    // 保留 pending 绝不重放旧 refreshToken（重放会被判死），
                    // 也不清账号；access 还有效就继续用并验证，过期后才提示重登。
                    authStatus = .offline
                    errorText = "云端续期结果未确认，账号已保留。"
                    if credentials?.expiresAt.map({ $0 > Date() }) == true { scheduleAuthRetry() }
                }
            }
            throw error
        }
    }

    private func requireRenewal() {
        if var saved = credentials {
            saved.requiresRenewal = true
            credentials = saved
            try? persistence.saveCredentials(saved)
        }
        expiryTask?.cancel()
        expiryTask = nil
        authStatus = .renewalRequired
        // 账号保留在本机（资料/聊天不动），只是云端需重新登录恢复。
        if credentials != nil { phase = .signedIn }
    }

    @ObservationIgnored private var authRetryTask: Task<Void, Never>?
    /// 后端/网络恢复后自动重试，不让用户手动重登。退避 15s，成功即停。
    private func scheduleAuthRetry() {
        guard foregroundActive, authRetryTask == nil else { return }
        let epoch = generation
        authRetryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard let self, !Task.isCancelled else { return }
            self.authRetryTask = nil
            guard self.foregroundActive, self.generation == epoch else { return }
            if self.credentials == nil { self.started = false; await self.start() }
            else if !self.canUseServer { await self.refreshUser() }
        }
    }

    /// 只有确定未被后端消费的失败才允许下次再发 refresh。
    private static func refreshDefinitelyNotConsumed(_ error: BackendError) -> Bool {
        switch error {
        case .gatewayChallenge: return true
        case .http(let status, _, _): return status == 429 || (400..<500).contains(status)
        default: return false
        }
    }

    private func tokenForRequest() async throws -> String {
        if let task = refreshTask, let id = refreshID {
            return try await finishRefresh(task, id: id, epoch: generation)
        }
        guard let saved = credentials else { throw BackendError.unauthorized }
        guard !saved.requiresRenewal else { throw BackendError.sessionUnavailable }
        if saved.refreshPending {
            // 结果未确认不重放；access 还有效先用它，临近过期才走 renewedToken 的拦截。
            if let expiry = saved.expiresAt, expiry.timeIntervalSinceNow > 45 { return saved.accessToken }
            return try await renewedToken()
        }
        if let expiry = saved.expiresAt, expiry.timeIntervalSinceNow <= 45 { return try await renewedToken() }
        return saved.accessToken
    }

    /// Read-only requests may be repeated ONCE after a trusted JSON401 and a single-flight rotate.
    /// No automatic retry is applied to login/register/logout or other mutating operations.
    private func authorized<T>(_ operation: (String) async throws -> T) async throws -> (T, String) {
        let epoch = generation
        let token = try await tokenForRequest()
        guard generation == epoch else { throw CancellationError() }
        do {
            let value = try await operation(token)
            guard generation == epoch, credentials?.accessToken == token,
                  credentials?.requiresRenewal != true else { throw CancellationError() }
            return (value, token)
        } catch let error as BackendError where error.isUnauthorized {
            guard generation == epoch else { throw CancellationError() }
            let replacement = try await renewedToken(rejected: token)
            guard generation == epoch else { throw CancellationError() }
            do {
                let value = try await operation(replacement)
                guard generation == epoch, credentials?.accessToken == replacement,
                      credentials?.requiresRenewal != true else { throw CancellationError() }
                return (value, replacement)
            } catch let retry as BackendError where retry.isUnauthorized {
                if generation == epoch, credentials?.accessToken == replacement { requireRenewal() }
                throw retry
            }
        }
    }

    private func handleReadFailure(_ error: Error, epoch: UInt64) {
        guard generation == epoch, !(error is CancellationError) else { return }
        if let backend = error as? BackendError, backend.isAccountDisabled {
            requireRenewal()
        } else if let backend = error as? BackendError, backend.isUnauthorized {
            // 单次 401 先自动续期重试，不直接判定账号失效。
            authStatus = .offline
            scheduleAuthRetry()
        } else if requiresReauthentication {
            authStatus = .renewalRequired
        } else {
            authStatus = .offline
            scheduleAuthRetry()
        }
        if credentials != nil { phase = .signedIn }
        errorText = userMessage(error)
    }

    private func markOnline() {
        guard credentials?.requiresRenewal != true else { return }
        authStatus = .online
        errorText = nil
        scheduleRenewal()
    }

    func membershipPlans() async throws -> [MembershipPlan] {
        try await authorized { _ in try await self.client.membershipPlans() }.0
    }

    func membershipProviders() async throws -> [MembershipProvider] {
        try await authorized { _ in try await self.client.membershipProviders() }.0
    }

    func createMembershipOrder(planID: Int64, provider: String) async throws -> MembershipOrder {
        try await authorized { token in
            try await self.client.createMembershipOrder(token: token, planID: planID, provider: provider)
        }.0
    }

    func membershipOrder(orderNo: String) async throws -> MembershipOrder {
        try await authorized { token in
            try await self.client.membershipOrder(token: token, orderNo: orderNo)
        }.0
    }

    func refreshUser() async {
        guard !isTestMode, credentials != nil else { return }
        let epoch = generation
        do {
            let (profile, token) = try await authorized { try await self.client.me(token: $0) }
            guard generation == epoch, credentials?.accessToken == token else { return }
            guard profile.enabled, credentials?.userID == nil || credentials?.userID == profile.id else {
                requireRenewal()
                return
            }
            if let saved = credentials, saved.userID == nil {
                let migrated = AuthSessionCredentials(accessToken: saved.accessToken, refreshToken: saved.refreshToken,
                    expiresAt: saved.expiresAt, userID: profile.id, origin: saved.origin)
                try persistence.saveCredentials(migrated)
                credentials = migrated
            }
            user = profile
            verifiedAt = Date()
            phase = .signedIn
            markOnline()
            persistSnapshot()
        } catch { handleReadFailure(error, epoch: epoch) }
    }

    func loadServerModels() async {
        guard !isTestMode, credentials != nil else {
            serverModelsError = isTestMode ? "当前为界面测试模式，没有真实服务器模型。" : nil
            return
        }
        let epoch = generation
        do {
            let (models, _) = try await authorized { try await self.client.serverModels(token: $0) }
            guard generation == epoch else { return }
            serverModels = models
            serverModelsError = nil
            // A successful catalog doesn't independently restore a revoked/local-only profile.
            if user != nil { markOnline() }
            persistSnapshot()
        } catch {
            guard generation == epoch, !(error is CancellationError) else { return }
            serverModelsError = userMessage(error)
            handleReadFailure(error, epoch: epoch)
        }
    }

    /// Adopt public-only background cache on foreground activation. It cannot
    /// alter identity, credentials, balance, model readiness, or local messages.
    func adoptBackgroundPublicConfig() async {
        guard !isTestMode else { return }
        let epoch = generation
        guard let snapshot = await BackgroundPublicConfigStore.shared.load(origin: BackendConfig.baseURL),
              epoch == generation, !Task.isCancelled,
              snapshot.fetchedAt > (publicConfigUpdatedAt ?? .distantPast) else { return }
        publicConfig = snapshot.publicConfig
        publicConfigUpdatedAt = snapshot.fetchedAt
        persistSnapshot()
    }

    func loadPublicConfig() async {
        guard !isTestMode || publicConfig == nil else { return }
        let epoch = generation
        do {
            let config = try await client.publicConfig()
            guard generation == epoch else { return }
            publicConfig = config
            publicConfigUpdatedAt = Date()
            persistSnapshot()
        } catch {
            // Optional discovery failure never changes cloud authorization or local entry.
        }
    }

    func loadLedger() async {
        guard !isTestMode, credentials != nil else {
            ledgerError = isTestMode ? "当前为界面测试模式，没有真实云端账户。" : nil
            return
        }
        let epoch = generation
        doingNetworkWork = true
        defer { if generation == epoch { doingNetworkWork = false } }
        do {
            let (page, _) = try await authorized { try await self.client.ledger(token: $0, page: 0, size: 20) }
            guard generation == epoch else { return }
            ledger = page
            user = user.map {
                BackendUser(id: $0.id, username: $0.username, role: $0.role,
                            tokenBalance: page.balance, inviteCode: $0.inviteCode,
                            inviteCount: $0.inviteCount, enabled: $0.enabled,
                            createdAt: $0.createdAt, lastLoginAt: $0.lastLoginAt)
            }
            ledgerError = nil
            markOnline()
            persistSnapshot()
        } catch {
            guard generation == epoch, !(error is CancellationError) else { return }
            ledgerError = userMessage(error)
            handleReadFailure(error, epoch: epoch)
        }
    }

    nonisolated static func tokenText(_ value: Int64) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "zh_CN")
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    nonisolated static func compactTokenText(_ value: Int64) -> String {
        if value >= 100_000_000 { return String(format: "%.2f 亿", Double(value) / 100_000_000) }
        if value >= 10_000 { return String(format: "%.2f 万", Double(value) / 10_000) }
        return "\(value)"
    }

    private static func isoString(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    private func userMessage(_ error: Error) -> String {
        if let backend = error as? BackendError { return backend.errorDescription ?? "请求失败" }
        return "请求未完成，请解锁设备并检查网络后重试。"
    }
}

struct BackendUploadLimits: Equatable, Sendable {
    let fileBytes: Int64
    let imageBytes: Int64
    let historyMessages: Int
    let historyChars: Int
    let conversations: Int

    static let fallback = BackendUploadLimits(fileBytes: 8 * 1024 * 1024,
                                              imageBytes: 10 * 1024 * 1024,
                                              historyMessages: 2000,
                                              historyChars: 2_000_000,
                                              conversations: 200)

    init(fileBytes: Int64, imageBytes: Int64, historyMessages: Int, historyChars: Int, conversations: Int) {
        self.fileBytes = max(1_024, min(fileBytes, 64 * 1024 * 1024))
        self.imageBytes = max(1_024, min(imageBytes, 32 * 1024 * 1024))
        self.historyMessages = max(1, historyMessages)
        self.historyChars = max(1, historyChars)
        self.conversations = max(1, conversations)
    }

    init(_ config: BackendPublicConfig) {
        self.init(fileBytes: config.maxUploadBytes, imageBytes: config.maxImageBytes,
                  historyMessages: config.maxHistoryMessages, historyChars: config.maxHistoryChars,
                  conversations: config.maxConversations)
    }
}
