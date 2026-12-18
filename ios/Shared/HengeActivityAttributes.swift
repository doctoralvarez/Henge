import ActivityKit
import Foundation

/// What the Live Activity shows of a running Mac. Both the app and the extension are built with this file.
struct HengeActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable { case running, background, hot, stopped }
        var phase: Phase
        var freeBytes: Int64?
        var buildMode: Bool
    }
    var name: String
    var started: Date
}
