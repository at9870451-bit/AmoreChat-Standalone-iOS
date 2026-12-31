import Foundation

// macOS host selfcheck shim（不在 Xcode target 的 source 里，只被
// scripts/native_selfcheck.sh 的 swiftc 命令引用）：宿主 selfcheck 不编译
// Objective-C++ 桥 AmoreCoreBridge，这里提供与生产 AmoreCore 同名的空实现。
// 所有调用返回 nil，调用方自动回退原 Swift 实现（与桥失败同语义）。
enum AmoreCore {
    static let opLockStrip = 0
    static let opLockVisible = 1
    static let opSummaryClean = 2

    struct UTF8State {
        var remaining = 0
        var lo: UInt8 = 0x80
        var hi: UInt8 = 0xBF
    }

    static func tokensBatch(_ texts: [String]) -> [Int]? { nil }
    static func transform(op: Int, text: String) -> String? { nil }
    static func lockDecided(_ text: String) -> Bool? { nil }
    static func jsonEscape(_ data: Data) -> Data? { nil }
    static func crc32(_ data: Data, state: UInt32) -> UInt32? { nil }
    static func utf8Validate(_ data: Data, state: inout UTF8State) -> Bool? { nil }
}
