import RouteSimCore
import SwiftUI

/// A card at the top of the map that explains one thing and offers one button.
struct NoticeCard: View {
    let icon: String
    let color: Color
    let title: String
    let text: String
    var button: String?
    var action: () -> Void = {}

    var body: some View {
        HStack(spacing: 12) {
            IconBadge(systemImage: icon, color: color, size: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(text).font(.footnote).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let button {
                Button(button, action: action)
                    .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
            }
        }
        .padding(14)
        .glassCard()
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

/// Guides through "mobile data off for a moment and on again".
struct MobileDataCard: View {
    let step: MobileDataGuide.Step

    var body: some View {
        switch step {
        case .switchOff:
            NoticeCard(icon: "antenna.radiowaves.left.and.right.slash", color: .orange, title: "Mobile Daten kurz ausschalten",
                       text: "Kontrollzentrum öffnen und auf mobile Daten tippen. RouteSim verbindet sich dann sofort.")
        case .connecting:
            NoticeCard(icon: "hourglass", color: Theme.accent, title: "Verbinde…",
                       text: "Mobile Daten noch kurz aus lassen.")
        case .switchOn:
            NoticeCard(icon: "antenna.radiowaves.left.and.right", color: .green, title: "Jetzt wieder einschalten",
                       text: "RouteSim ist verbunden. Die Verbindung bleibt bestehen, wenn du die mobilen Daten wieder einschaltest.")
        case .done:
            NoticeCard(icon: "checkmark", color: .green, title: "Fertig", text: "Es läuft jetzt mit mobilen Daten weiter.")
        }
    }
}
