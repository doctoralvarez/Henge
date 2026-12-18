import ActivityKit
import SwiftUI
import WidgetKit

@main
struct HengeActivityBundle: WidgetBundle {
    var body: some Widget { HengeActivityWidget() }
}

struct HengeActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: HengeActivityAttributes.self) { context in
            MacActivityCard(name: context.attributes.name, started: context.attributes.started, state: context.state, stale: context.isStale)
                .widgetURL(URL(string: "henge://mac"))
        } dynamicIsland: { context in
            let look = MacLook(context.state, stale: context.isStale)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: look.symbol).font(.title2).foregroundStyle(look.tint)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.attributes.name).font(.headline).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    MacUptime(started: context.attributes.started, show: look.alive).font(.headline)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    MacFacts(state: context.state, look: look)
                }
            } compactLeading: {
                Image(systemName: look.symbol).foregroundStyle(look.tint)
            } compactTrailing: {
                MacUptime(started: context.attributes.started, show: look.alive).font(.caption2).frame(maxWidth: 52)
            } minimal: {
                Image(systemName: look.symbol).foregroundStyle(look.tint)
            }
            .widgetURL(URL(string: "henge://mac"))
        }
    }
}

/// How each state looks: never by colour alone.
struct MacLook {
    let symbol: String
    let tint: Color
    let label: LocalizedStringKey
    let alive: Bool

    init(_ state: HengeActivityAttributes.ContentState, stale: Bool) {
        if stale && state.phase != .stopped {
            symbol = "questionmark.circle"; tint = .secondary; label = "No news from Henge"; alive = false
            return
        }
        switch state.phase {
        case .running: symbol = "macwindow"; tint = .green; label = "Running"; alive = true
        case .background: symbol = "macwindow.on.rectangle"; tint = .blue; label = "Running in the background"; alive = true
        case .hot: symbol = "thermometer.high"; tint = .orange; label = "Running hot"; alive = true
        case .stopped: symbol = "power"; tint = .secondary; label = "Off"; alive = false
        }
    }
}

struct MacUptime: View {
    let started: Date
    let show: Bool
    var body: some View {
        if show {
            Text(timerInterval: started...started.addingTimeInterval(7 * 86400), countsDown: false)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
        } else {
            Text(verbatim: "–")
        }
    }
}

struct MacFacts: View {
    let state: HengeActivityAttributes.ContentState
    let look: MacLook
    var body: some View {
        HStack {
            Text(look.label).foregroundStyle(look.tint)
            if state.buildMode { Label("Build mode", systemImage: "hammer.fill").labelStyle(.iconOnly) }
            Spacer()
            if let free = state.freeBytes {
                Text("\(free.formatted(.byteCount(style: .file))) free").foregroundStyle(.secondary)
            }
        }
        .font(.subheadline)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
}

/// The Lock Screen and the notification-style banner.
struct MacActivityCard: View {
    let name: String
    let started: Date
    let state: HengeActivityAttributes.ContentState
    let stale: Bool
    var body: some View {
        let look = MacLook(state, stale: stale)
        HStack(spacing: 14) {
            Image(systemName: look.symbol)
                .font(.title2)
                .foregroundStyle(look.tint)
                .frame(width: 44, height: 44)
                .background(look.tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(name).font(.headline).lineLimit(1)
                    Spacer()
                    MacUptime(started: started, show: look.alive).font(.headline).frame(maxWidth: 90, alignment: .trailing)
                }
                MacFacts(state: state, look: look)
            }
        }
        .padding(16)
    }
}
