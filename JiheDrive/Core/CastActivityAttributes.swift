import ActivityKit
import Foundation

/// 灵动岛 / 锁屏 Live Activity：CarPlay 投屏进行中（本地开启，不走 APNs）
struct CastActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var detail: String
        var sizeText: String
        var dashboard: Bool
        var startedAt: Date
    }

    var sessionID: String
}
