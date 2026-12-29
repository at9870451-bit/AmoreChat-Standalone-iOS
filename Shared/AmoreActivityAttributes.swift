import ActivityKit
import Foundation

/// 灵动岛 / 锁屏 Live Activity 属性：主 App 与 Widget 扩展共用同一份定义。
struct AmoreActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var message: String
        var updatedAt: Date
    }
    var personaName: String
}
