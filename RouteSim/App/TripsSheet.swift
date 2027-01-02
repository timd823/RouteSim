import RouteSimCore
import SwiftUI

/// Favourites and history. A tap plans the trip, the play button starts it at once.
struct TripsSheet: View {
    let onPlan: (SavedTrip) -> Void
    let onStart: (SavedTrip) -> Void
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var trips: TripStore
    @Environment(\.dismiss) private var dismiss
    @State private var renaming: SavedTrip?
    @State private var newName = ""
    @State private var confirmClear = false

    var body: some View {
        let favorites = trips.library.favorites, history = trips.library.history.filter { !$0.favorite }
        NavigationStack {
            List {
                if !favorites.isEmpty {
                    Section("Favoriten") { ForEach(favorites) { row($0) } }
                        .listRowBackground(Theme.row)
                }
                if !history.isEmpty {
                    Section("Verlauf") { ForEach(history) { row($0) } }
                        .listRowBackground(Theme.row)
                }
            }
            .backdrop(.orange)
            .animation(.smooth, value: trips.library)
            .overlay {
                if trips.library.trips.isEmpty {
                    ContentUnavailableView("Noch nichts gespeichert", systemImage: "star",
                                           description: Text("Alles, was du startest, landet hier. Mit dem Stern wird es zum Favoriten."))
                }
            }
            .navigationTitle("Favoriten & Verlauf")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Fertig") { dismiss() } }
                if !history.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Verlauf löschen", systemImage: "trash") { confirmClear = true }
                    }
                }
            }
            .confirmationDialog("Verlauf löschen? Favoriten bleiben.", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Verlauf löschen", role: .destructive) { trips.change { $0.clearHistory() } }
            }
            .alert("Umbenennen", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $newName)
                Button("Sichern") {
                    if let id = renaming?.id { trips.change { $0.rename(id, to: newName) } }
                }
                Button("Abbrechen", role: .cancel) {}
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ trip: SavedTrip) -> some View {
        HStack(spacing: 12) {
            Button {
                onPlan(trip)
                dismiss()
            } label: {
                HStack(spacing: 12) {
                    IconBadge(systemImage: PlanMode(trip.mode).systemImage, color: PlanMode(trip.mode).tint, size: 38)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(trip.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                        Text(detail(trip)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                trips.change { $0.setFavorite(!trip.favorite, trip) }
            } label: {
                Image(systemName: trip.favorite ? "star.fill" : "star")
                    .foregroundStyle(trip.favorite ? Color.yellow : Color.secondary)
                    .contentTransition(.symbolEffect(.replace))
            }
            .accessibilityLabel(trip.favorite ? "Aus Favoriten entfernen" : "Zu Favoriten")
            Button {
                onStart(trip)
                dismiss()
            } label: {
                Image(systemName: "play.fill")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(Theme.gradient(PlanMode(trip.mode).tint), in: Circle())
            }
            .disabled(!model.hasPairing)
            .accessibilityLabel("Sofort starten")
        }
        .buttonStyle(.borderless)
        .swipeActions {
            Button("Löschen", systemImage: "trash", role: .destructive) { trips.change { $0.remove(trip.id) } }
            Button("Umbenennen", systemImage: "pencil") {
                newName = trip.name
                renaming = trip
            }
            .tint(.blue)
        }
    }

    private func detail(_ trip: SavedTrip) -> String {
        let when = trip.lastUsed.formatted(.relative(presentation: .named))
        guard let plan = trip.plan else { return "Fester Standort · \(when)" }
        return "\(plan.mode.title) · \(kilometres(plan.length)) · \(when)"
    }
}

func kilometres(_ metres: Double) -> String {
    metres < 1000 ? "\(Int(max(0, metres) / 10) * 10) m" : String(format: "%.1f km", locale: .current, metres / 1000)
}
