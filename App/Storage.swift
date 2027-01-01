import SwiftUI

// Storage is what FilmDeck keeps on this iPhone: downloads, which stay until
// they are removed, and cache, which the app can always fetch again. The
// Drive is named apart from both, because nothing here changes it.
struct StorageView: View {
    @Environment(Deck.self) private var deck
    @State private var confirming = false

    var body: some View {
        let downloads = deck.downloads
        let use = downloads.usage
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(Bytes.text(use.downloads + use.cache))
                        .font(.deck(32, .bold, relativeTo: .largeTitle))
                        .foregroundStyle(Palette.text)
                    Text("Used by FilmDeck")
                        .font(.deck(14, relativeTo: .subheadline))
                        .foregroundStyle(Palette.dim)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("storage-used")
                group("This iPhone") {
                    fact("arrow.down.circle", "Downloads", Bytes.text(use.downloads), id: "storage-downloads")
                    divider
                    fact("photo.on.rectangle", "Cache", Bytes.text(use.cache), id: "storage-cache")
                    divider
                    fact("iphone", "Free Space", use.free.map { Bytes.text($0) } ?? "Unknown", id: "storage-free")
                }
                group("Downloads") {
                    if downloads.entries.isEmpty {
                        fact("tray", "No Downloads", nil, id: "storage-empty")
                    }
                    ForEach(downloads.entries) { entry in
                        row(entry)
                        if entry.id != downloads.entries.last?.id { divider }
                    }
                }
                group("Google Drive") {
                    fact("externaldrive", "FilmDeck Drive", driveWords, id: "storage-drive")
                }
                VStack(spacing: 0) {
                    Button { Task { await deck.clearCache() } } label: {
                        action("Clear Cache", busy: downloads.clearing)
                    }
                    .buttonStyle(.plain)
                    .disabled(downloads.clearing)
                    .accessibilityIdentifier("storage-clear")
                    if !downloads.entries.isEmpty {
                        divider
                        Button { confirming = true } label: {
                            action("Remove All Downloads", danger: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("storage-remove-all")
                    }
                }
                .background(Palette.tile, in: .rect(cornerRadius: Palette.corner))
            }
            .padding(.horizontal, Palette.gutter)
            .padding(.top, 16)
            .padding(.bottom, 40)
        }
        .navigationTitle("Storage")
        .navigationBarTitleDisplayMode(.inline)
        .modifier(DoneButton())
        .confirmationDialog("Remove all downloads from this iPhone?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Remove All Downloads", role: .destructive) { Task { await downloads.removeAll() } }
            Button("Cancel", role: .cancel) {}
        }
        .task {
            await downloads.measure()
            if downloads.listing != .ready { await downloads.fetchShared() }
        }
        .task(id: downloads.entries.map(\.stage)) { await downloads.measure() }
    }

    // How much the shared Drive holds. It is not on this iPhone.
    private var driveWords: String {
        let downloads = deck.downloads
        switch downloads.listing {
        case .ready:
            return downloads.shared.count == 1 ? "1 title" : "\(downloads.shared.count) titles"
        case .failed: return "Unavailable"
        case .unknown, .legacy: return ""
        }
    }

    private var divider: some View {
        Rectangle().fill(Palette.line).frame(height: 1).padding(.leading, 50)
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.deck(13, .semibold, relativeTo: .footnote))
                .foregroundStyle(Palette.mute)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) { content() }
                .background(Palette.tile, in: .rect(cornerRadius: Palette.corner))
        }
    }

    private func fact(_ symbol: String, _ title: String, _ value: String?, id: String) -> some View {
        SettingRow(symbol: symbol, title: title, value: value, chevron: false)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(id)
    }

    private func action(_ title: String, busy: Bool = false, danger: Bool = false) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.deck(16, .semibold))
                .foregroundStyle(danger ? Palette.alert : Palette.text)
            Spacer(minLength: 8)
            if busy { ProgressView().tint(Palette.text) }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }

    // One download, with where it stands and the way to take it off the phone.
    private func row(_ entry: Download) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.heading)
                    .font(.deckBody)
                    .foregroundStyle(Palette.text)
                    .lineLimit(2)
                Text(entry.label)
                    .font(.deck(13, .medium, relativeTo: .footnote))
                    .foregroundStyle(entry.stage == .stopped ? Palette.alert : Palette.mute)
                    .lineLimit(2)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("storage-item-" + entry.key)
            Spacer(minLength: 8)
            Button(entry.stage == .done ? "Remove" : "Cancel") {
                Task { await deck.downloads.remove(entry.key) }
            }
            .buttonStyle(PillButtonStyle(danger: entry.stage == .done))
            .accessibilityLabel((entry.stage == .done ? "Remove " : "Cancel ") + entry.heading)
            .accessibilityIdentifier("storage-remove-" + entry.key)
        }
        .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 8)
        .frame(minHeight: 60)
    }
}
