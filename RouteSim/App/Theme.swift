import RouteSimCore
import SwiftUI

/// Colours and glass building blocks. Liquid Glass on iOS 26 and later, blurred material before.
enum Theme {
    static let accent = Color(red: 0.16, green: 0.45, blue: 1.0)
    static let cardRadius: CGFloat = 30

    static func gradient(_ color: Color) -> LinearGradient {
        LinearGradient(colors: [color.opacity(0.75), color], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// Row colour of the forms: lets the backdrop shine through.
    static var row: some View { Rectangle().fill(.thinMaterial) }
}

extension TravelMode {
    var tint: Color {
        switch self {
        case .walking: return .green
        case .cycling: return .orange
        case .driving: return Theme.accent
        case .train: return Color(red: 0.49, green: 0.34, blue: 0.96)
        }
    }
}

extension PlanMode {
    var tint: Color { travel?.tint ?? .pink }
}

extension View {
    /// A glass surface behind the view.
    @ViewBuilder
    func glass<S: Shape>(in shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(.regular.tint(tint).interactive(interactive), in: shape)
        } else {
            background((tint ?? .clear).opacity(0.7), in: shape)
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(.white.opacity(0.25), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
        }
    }

    func glassCard() -> some View {
        glass(in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }

    /// Floating button directly over the map.
    @ViewBuilder
    func glassButton(tint: Color) -> some View {
        if #available(iOS 26.0, *) {
            buttonStyle(.glassProminent).tint(tint).buttonBorderShape(.capsule).controlSize(.large)
        } else {
            solidButton(tint: tint)
        }
    }

    /// Main button on a card. Glass does not stack well on glass, so it is solid.
    func solidButton(tint: Color) -> some View {
        buttonStyle(.borderedProminent).tint(tint).buttonBorderShape(.capsule).controlSize(.large)
    }

    /// Soft colours behind a form.
    func backdrop(_ color: Color) -> some View {
        scrollContentBackground(.hidden).background(Backdrop(color: color).ignoresSafeArea())
    }
}

/// Lets neighbouring glass shapes blend into each other.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 10
    @ViewBuilder var content: Content

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

struct Backdrop: View {
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let size = max(geo.size.width, 1)
            ZStack {
                Color(.systemGroupedBackground)
                Circle().fill(color.opacity(0.45)).frame(width: size)
                    .blur(radius: 90).offset(x: -size * 0.35, y: -size * 0.45)
                Circle().fill(Color.cyan.opacity(0.28)).frame(width: size * 0.8)
                    .blur(radius: 100).offset(x: size * 0.45, y: size * 0.35)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
    }
}

/// Small rounded label.
struct Chip: View {
    let text: String
    let systemImage: String
    var color: Color = .secondary

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .foregroundStyle(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(color.opacity(0.14), in: Capsule())
    }
}

/// Icon in a coloured circle for lists and headers.
struct IconBadge: View {
    let systemImage: String
    let color: Color
    var size: CGFloat = 30

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: size * 0.48, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Theme.gradient(color), in: Circle())
    }
}

/// Speedometer.
struct SpeedGauge: View {
    let kmh: Double
    let maximum: Double
    let color: Color

    private static let sweep = 0.75

    var body: some View {
        let fraction = min(1, max(0, kmh / max(maximum, 1)))
        ZStack {
            arc(1).stroke(.primary.opacity(0.1), style: StrokeStyle(lineWidth: 11, lineCap: .round))
            arc(fraction)
                .stroke(AngularGradient(colors: [color.opacity(0.45), color], center: .center,
                                        startAngle: .degrees(125), endAngle: .degrees(415)),
                        style: StrokeStyle(lineWidth: 11, lineCap: .round))
                .opacity(fraction > 0.005 ? 1 : 0)
            VStack(spacing: -2) {
                Text("\(Int(kmh.rounded()))")
                    .font(.system(size: 42, weight: .bold, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText(value: kmh))
                Text("km/h").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
        }
        .padding(6)
        .frame(width: 130, height: 130)
        .animation(.smooth(duration: 0.8), value: kmh)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Geschwindigkeit \(Int(kmh.rounded())) km/h")
    }

    private func arc(_ fraction: Double) -> some Shape {
        Circle().trim(from: 0, to: Self.sweep * fraction).rotation(.degrees(135))
    }
}

/// German speed limit sign; above 200 the one that ends all limits.
struct LimitSign: View {
    let kmh: Double
    var size: CGFloat = 40

    var body: some View {
        ZStack {
            Circle().fill(.white)
            if kmh >= SpeedZone.unlimited {
                Circle().strokeBorder(.black, lineWidth: size * 0.04)
                Rectangle().fill(.black).frame(width: size * 0.09, height: size * 0.92).rotationEffect(.degrees(45))
            } else {
                Circle().strokeBorder(Color(red: 0.8, green: 0.05, blue: 0.1), lineWidth: size * 0.13)
                Text("\(Int(kmh))")
                    .font(.system(size: size * (kmh >= 100 ? 0.32 : 0.4), weight: .heavy, design: .rounded))
                    .foregroundStyle(.black)
            }
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(kmh >= SpeedZone.unlimited ? "Kein Tempolimit" : "Tempolimit \(Int(kmh))")
    }
}

/// Progress along the route with a dot for every stop.
struct RouteProgress: View {
    let plan: RoutePlan
    let sample: MotionSample

    var body: some View {
        let total = max(sample.distanceTravelled + sample.distanceRemaining, 1)
        GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.18)).frame(height: 6)
                Capsule().fill(Theme.gradient(plan.mode.tint))
                    .frame(width: max(6, width * sample.distanceTravelled / total), height: 6)
                if plan.stations.count <= 30 && sample.lap == 0 {
                    ForEach(plan.stations) { stop in
                        Circle().fill(.background).frame(width: 9, height: 9)
                            .overlay(Circle().stroke(plan.mode.tint, lineWidth: 2))
                            .offset(x: min(width - 9, max(0, width * stop.distance / total - 4.5)))
                    }
                }
                Circle().fill(.white).frame(width: 12, height: 12)
                    .overlay(Circle().stroke(plan.mode.tint, lineWidth: 3))
                    .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                    .offset(x: min(width - 12, max(0, width * sample.distanceTravelled / total - 6)))
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 12)
        .animation(.linear(duration: 0.8), value: sample.distanceTravelled)
        .accessibilityHidden(true)
    }
}
