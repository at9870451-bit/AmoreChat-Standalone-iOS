import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// 其他应用检测（iOS 限制内能测的上限）。
///
/// iOS 沙盒不允许读取其他 App 的后台进程、是否在运行、是否在线、当前前台是哪个 App，
/// 公开 API 没有这个能力（私有 API 已在 fix31 全部删除，不再引入）。
/// 唯一能测的是：对已在 Info.plist `LSApplicationQueriesSchemes` 声明过的 URL Scheme
/// 调用 `canOpenURL`，判断对应 App 是否已安装。结果只是「已安装 / 未检测到」，
/// 不代表它在后台运行或在线；未声明 Scheme、或对方改了 Scheme 的 App 测不到，
/// 会显示「未检测到」，不能据此断定没装。
struct OtherAppProbe: Identifiable, Equatable {
    let name: String
    let scheme: String
    var id: String { scheme }
}

enum OtherAppPresence {
    /// 常用 App 预设（Scheme 须与 Info.plist LSApplicationQueriesSchemes 一致，系统上限 50 个）。
    static let probes: [OtherAppProbe] = [
        .init(name: "微信", scheme: "weixin"),
        .init(name: "QQ", scheme: "mqq"),
        .init(name: "支付宝", scheme: "alipays"),
        .init(name: "淘宝", scheme: "taobao"),
        .init(name: "抖音", scheme: "snssdk1128"),
        .init(name: "小红书", scheme: "xhsdiscover"),
        .init(name: "哔哩哔哩", scheme: "bilibili"),
        .init(name: "微博", scheme: "sinaweibo"),
        .init(name: "知乎", scheme: "zhihu"),
        .init(name: "拼多多", scheme: "pinduoduo"),
        .init(name: "京东", scheme: "openApp.jdMobile"),
        .init(name: "美团", scheme: "imeituan"),
        .init(name: "饿了么", scheme: "eleme"),
        .init(name: "高德地图", scheme: "iosamap"),
        .init(name: "百度地图", scheme: "baidumap"),
        .init(name: "QQ音乐", scheme: "qqmusic"),
        .init(name: "网易云音乐", scheme: "orpheus"),
        .init(name: "Telegram", scheme: "tg"),
        .init(name: "WhatsApp", scheme: "whatsapp"),
        .init(name: "X", scheme: "twitter"),
        .init(name: "YouTube", scheme: "youtube"),
        .init(name: "Chrome", scheme: "googlechrome"),
        .init(name: "Gmail", scheme: "googlegmail"),
    ]

    /// 返回已检测到安装的 Scheme 集合。只能测安装，测不了后台进程/在线。
    @MainActor
    static func installedSchemes() -> Set<String> {
        #if canImport(UIKit)
        var found: Set<String> = []
        for probe in probes {
            guard let url = URL(string: "\(probe.scheme)://") else { continue }
            if UIApplication.shared.canOpenURL(url) { found.insert(probe.scheme) }
        }
        return found
        #else
        return []
        #endif
    }
}
