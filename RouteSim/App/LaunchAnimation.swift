import RouteSimCore
import SwiftUI

/// Short animation when a simulation starts: the vehicle races along a road to its flag.
struct LaunchAnimation: View {
    let mode: PlanMode
    let destination: String
    let done: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false
    @State private var travelled = 0.0
    @State private var arrived = false
    @State private var ripple = false

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial).opacity(visible ? 0.75 : 0).ignoresSafeArea()
            VStack(spacing: 22) {
                if mode == .fixed { pin } else { road }
                VStack(spacing: 4) {
                    Text(mode == .fixed ? "Standort wird gesetzt" : "Los geht's!")
                        .font(.system(.title2, design: .rounded).weight(.bold))
                        .lineLimit(1).minimumScaleFactor(0.7)
                    Text(destination).font(.headline).foregroundStyle(.secondary)
                        .lineLimit(2).multilineTextAlignment(.center)
                }
            }
            .padding(28)
            .frame(maxWidth: 330)
            .glassCard()
            .scaleEffect(visible ? 1 : 0.8)
            .opacity(visible ? 1 : 0)
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .sensoryFeedback(.impact(weight: .medium), trigger: visible) { _, new in new }
        .sensoryFeedback(.success, trigger: arrived) { _, new in new }
        .task { await play() }
    }

    private var road: some View {
        GeometryReader { geo in
            let shape = RoadShape()
            ZStack {
                shape.stroke(.primary.opacity(0.12), style: StrokeStyle(lineWidth: 12, lineCap: .round))
                shape.trim(from: 0, to: travelled)
                    .stroke(Theme.gradient(mode.tint), style: StrokeStyle(lineWidth: 12, lineCap: .round))
                shape.stroke(.white.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [6, 8]))
                Image(systemName: "flag.checkered")
                    .font(.title2.weight(.bold)).foregroundStyle(mode.tint)
                    .symbolEffect(.bounce, value: arrived)
                    .position(RoadShape.point(1, in: geo.size))
                    .offset(x: 4, y: -26)
                IconBadge(systemImage: mode.systemImage, color: mode.tint, size: 46)
                    .overlay(Circle().stroke(.white, lineWidth: 3))
                    .shadow(color: mode.tint.opacity(0.5), radius: 10, y: 4)
                    .modifier(AlongRoad(progress: travelled, size: geo.size))
            }
        }
        .frame(width: 250, height: 110)
    }

    private var pin: some View {
        ZStack {
            ForEach(0..<3) { i in
                Circle().stroke(mode.tint.opacity(ripple ? 0 : 0.6), lineWidth: 3)
                    .frame(width: 70, height: 70)
                    .scaleEffect(ripple ? 2 : 0.6)
                    .animation(.easeOut(duration: 0.9).delay(0.35 + Double(i) * 0.18), value: ripple)
            }
            IconBadge(systemImage: "mappin", color: mode.tint, size: 70)
                .offset(y: arrived ? 0 : -60)
        }
        .frame(width: 250, height: 130)
    }

    private func play() async {
        if reduceMotion {
            travelled = 1
            arrived = true
            withAnimation(.easeOut(duration: 0.2)) { visible = true }
            try? await Task.sleep(for: .seconds(0.9))
        } else {
            withAnimation(.spring(duration: 0.35, bounce: 0.3)) { visible = true }
            if mode == .fixed {
                withAnimation(.bouncy(duration: 0.5, extraBounce: 0.15).delay(0.1)) { arrived = true }
                ripple = true
                try? await Task.sleep(for: .seconds(1.3))
            } else {
                withAnimation(.timingCurve(0.55, 0, 0.2, 1, duration: 1.15).delay(0.15)) { travelled = 1 }
                try? await Task.sleep(for: .seconds(1.25))
                arrived = true
                try? await Task.sleep(for: .seconds(0.35))
            }
        }
        withAnimation(.smooth(duration: 0.3)) { visible = false }
        try? await Task.sleep(for: .seconds(0.3))
        done()
    }
}

/// A gentle S-curve.
private struct RoadShape: Shape {
    static func point(_ t: Double, in size: CGSize) -> CGPoint {
        CGPoint(x: size.width * (0.08 + 0.84 * t), y: size.height * (0.62 - 0.3 * sin(t * 2 * .pi) - 0.1 * t))
    }

    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: Self.point(0, in: rect.size))
            for i in 1...60 { p.addLine(to: Self.point(Double(i) / 60, in: rect.size)) }
        }
    }
}

private struct AlongRoad: ViewModifier, Animatable {
    var progress: Double
    let size: CGSize

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content.position(RoadShape.point(progress, in: size))
    }
}
