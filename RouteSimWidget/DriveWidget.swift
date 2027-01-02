import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct RouteSimWidgets: WidgetBundle {
    var body: some Widget {
        PairingWidget()
        DriveWidget()
    }
}

/// Speed, next stop and arrival of a car or train drive.
struct DriveWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DriveActivityAttributes.self) { context in
            DriveCard(attributes: context.attributes, state: context.state, stale: context.isStale)
                .padding(16)
                .activityBackgroundTint(Color.black.opacity(0.55))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let a = context.attributes, s = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        ModeIcon(attributes: a, size: 26)
                        SpeedText(state: s, size: 22).fixedSize()
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    ArrivalText(state: s).padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    // The island is at most 160 points high, anything below is cut off.
                    VStack(spacing: 5) {
                        NextRow(state: s, stale: context.isStale)
                        DriveProgress(attributes: a, progress: s.progress)
                        DriveButtons(state: s).controlSize(.small)
                    }
                }
            } compactLeading: {
                Image(systemName: a.symbol).foregroundStyle(a.tint)
            } compactTrailing: {
                Text(s.finished ? "Ziel" : "\(s.speed) km/h")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(a.tint)
                    .contentTransition(.numericText(value: Double(s.speed)))
            } minimal: {
                Text("\(s.speed)").font(.caption2.weight(.bold).monospacedDigit()).foregroundStyle(a.tint)
            }
            .keylineTint(a.tint)
        }
    }
}

private extension DriveActivityAttributes {
    var symbol: String { isTrain ? "tram.fill" : "car.fill" }
    var tint: Color { isTrain ? Color(red: 0.62, green: 0.5, blue: 1) : Color(red: 0.35, green: 0.62, blue: 1) }
}

private struct DriveCard: View {
    let attributes: DriveActivityAttributes
    let state: DriveActivityAttributes.ContentState
    let stale: Bool

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                ModeIcon(attributes: attributes, size: 42)
                SpeedText(state: state, size: 34)
                if let limit = state.limit { LimitSign(limit: limit) }
                Spacer(minLength: 4)
                ArrivalText(state: state)
            }
            NextRow(state: state, stale: stale)
            DriveProgress(attributes: attributes, progress: state.progress)
            DriveButtons(state: state)
        }
        .foregroundStyle(.white)
    }
}

private struct ModeIcon: View {
    let attributes: DriveActivityAttributes
    let size: CGFloat

    var body: some View {
        Image(systemName: attributes.symbol)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(attributes.tint.gradient, in: Circle())
    }
}

private struct SpeedText: View {
    let state: DriveActivityAttributes.ContentState
    let size: CGFloat

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text("\(state.speed)")
                .font(.system(size: size, weight: .bold, design: .rounded).monospacedDigit())
                .contentTransition(.numericText(value: Double(state.speed)))
            Text("km/h").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
        }
        .lineLimit(1)
    }
}

private struct LimitSign: View {
    let limit: Int

    var body: some View {
        Text("\(limit)")
            .font(.system(size: 12, weight: .heavy, design: .rounded))
            .foregroundStyle(.black)
            .frame(width: 28, height: 28)
            .background(.white, in: Circle())
            .overlay(Circle().strokeBorder(.red, lineWidth: 3.5))
            .accessibilityLabel("Tempolimit \(limit)")
    }
}

private struct ArrivalText: View {
    let state: DriveActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            if state.finished {
                Label("Am Ziel", systemImage: "flag.checkered").font(.subheadline.weight(.semibold))
            } else if let arrival = state.arrival {
                Text("Ankunft").font(.caption2).foregroundStyle(.secondary)
                Text(arrival, style: .time).font(.title3.weight(.bold).monospacedDigit())
            }
        }
        .lineLimit(1)
    }
}

private struct NextRow: View {
    let state: DriveActivityAttributes.ContentState
    /// RouteSim has not reported for a while, e.g. because iOS ended it.
    let stale: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text(stale ? "RouteSim öffnen" : state.status).font(.caption.weight(.semibold))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(.white.opacity(0.16), in: Capsule())
            Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.secondary)
            Text(state.next).font(.subheadline.weight(.medium)).lineLimit(1)
            Spacer(minLength: 4)
            if let t = state.nextArrival, !state.finished {
                Text(t, style: .time).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }
}

private struct DriveProgress: View {
    let attributes: DriveActivityAttributes
    let progress: Double

    var body: some View {
        GeometryReader { geo in
            let x = max(6, geo.size.width * min(1, max(0, progress)))
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.18)).frame(height: 6)
                Capsule().fill(attributes.tint.gradient).frame(width: x, height: 6)
                Circle().fill(.white).frame(width: 12, height: 12).offset(x: min(geo.size.width - 12, max(0, x - 6)))
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 12)
        .accessibilityHidden(true)
    }
}

private struct DriveButtons: View {
    let state: DriveActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 10) {
            if !state.finished {
                Button(intent: DrivePauseIntent()) {
                    Label(state.paused ? "Weiter" : "Anhalten", systemImage: state.paused ? "play.fill" : "pause.fill")
                        .frame(maxWidth: .infinity)
                }
                .tint(state.paused ? .green : .orange)
            }
            Button(intent: DriveStopIntent()) {
                Label("Stopp", systemImage: "stop.fill").frame(maxWidth: .infinity)
            }
            .tint(.red)
        }
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
    }
}
