import ActivityKit
import SwiftUI
import WidgetKit

@main
struct AmoreChatWidgets: WidgetBundle {
    var body: some Widget { AmoreLiveActivity() }
}

/// 灵动岛 + 锁屏 Live Activity：显示 TA 的最新动态。
struct AmoreLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AmoreActivityAttributes.self) { context in
            HStack(spacing: 10) {
                Image(systemName: "heart.fill").foregroundStyle(.pink)
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.state.title).font(.headline).lineLimit(1)
                    Text(context.state.message).font(.subheadline).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding()
            // 手动点锁屏卡片直达 AmoreChat。注意：这是用户真点击的入口，
            // App 不能自己虚拟点击灵动岛（系统渲染、无合成触摸 API、后台挂起）。
            .widgetURL(URL(string: "amorechat://open"))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "heart.fill").foregroundStyle(.pink)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 2) {
                        Text(context.state.title).font(.headline).lineLimit(1)
                        Text(context.state.message).font(.caption).lineLimit(2)
                    }
                    // 展开态手动点击直达；紧凑/最小态点灵动岛系统默认就打开本 App。
                    .widgetURL(URL(string: "amorechat://open"))
                }
            } compactLeading: {
                Image(systemName: "heart.fill").foregroundStyle(.pink)
            } compactTrailing: {
                Text(context.attributes.personaName).font(.caption2).lineLimit(1)
            } minimal: {
                Image(systemName: "heart.fill").foregroundStyle(.pink)
            }
        }
    }
}
