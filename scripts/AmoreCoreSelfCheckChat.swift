import Foundation

// 见 AmoreCoreSelfCheck.swift：宿主 selfcheck 中依赖 ChatSession 的 AmoreCore 空实现。
// 只在 swiftc 命令同时包含 ChatModels.swift 时加入。
extension AmoreCore {
    static func memoryExtract(sessions: [ChatSession], limit: Int) -> [String]? { nil }
}
