import SwiftUI

struct PillButtonStyle: ButtonStyle {
    var danger = false
    @Environment(\.theme) private var theme
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.deck(14, .semibold, relativeTo: .subheadline))
            .foregroundStyle(danger ? theme.alert : theme.text)
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(minHeight: 36)
            .background(theme.text.opacity(configuration.isPressed ? 0.2 : 0.1), in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }
}

// What a Drive request offers right now: play it, cancel it, or retry and
// dismiss a failed one. Cancel and Dismiss show only when the service listed
// the exact request they apply to.
struct DriveActions: View {
    @Environment(Deck.self) private var deck
    let item: DriveItem
    let selection: Selection

    var body: some View {
        let library = deck.library
        HStack(spacing: 6) {
            if library.busyImports.contains(item.mediaKey) {
                ProgressView().tint(Palette.text).frame(width: 44, height: 44)
            } else if item.ready {
                Button { deck.play(selection) } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Palette.text)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Play \(selection.heading)")
                .accessibilityIdentifier("drive-play-" + item.mediaKey)
            } else if item.active {
                if item.canCancel {
                    Button("Cancel") { Task { await library.cancelImport(item) } }
                        .buttonStyle(PillButtonStyle())
                        .accessibilityLabel("Cancel \(selection.heading)")
                        .accessibilityIdentifier("drive-cancel-" + item.mediaKey)
                }
            } else if item.failed {
                Button("Retry") { Task { await library.retryImport(item) } }
                    .buttonStyle(PillButtonStyle())
                    .accessibilityLabel("Retry \(selection.heading)")
                    .accessibilityIdentifier("drive-retry-" + item.mediaKey)
                if item.canDismiss {
                    Button("Dismiss") { Task { await library.dismissImport(item) } }
                        .buttonStyle(PillButtonStyle())
                        .accessibilityLabel("Dismiss \(selection.heading)")
                        .accessibilityIdentifier("drive-dismiss-" + item.mediaKey)
                }
            }
        }
    }
}

// What a title's copy on this iPhone offers right now: download it, stop a
// download, try a stopped one again, or remove a finished one. None of it
// changes the Drive.
struct DeviceActions: View {
    @Environment(Deck.self) private var deck
    let entry: DriveEntry

    var body: some View {
        let downloads = deck.downloads
        let heading = deck.selection(entry).heading
        HStack(spacing: 2) {
            if let local = downloads.entry(entry.key) {
                switch local.stage {
                case .waiting, .loading:
                    Button { Task { await downloads.remove(entry.key) } } label: { ring(local.fraction) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Cancel download of \(heading)")
                        .accessibilityIdentifier("device-cancel-" + entry.key)
                case .stopped:
                    Button("Retry") { downloads.retry(entry.key) }
                        .buttonStyle(PillButtonStyle())
                        .accessibilityLabel("Retry download of \(heading)")
                        .accessibilityIdentifier("device-retry-" + entry.key)
                    Button { Task { await downloads.remove(entry.key) } } label: { glyph("xmark") }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Cancel download of \(heading)")
                        .accessibilityIdentifier("device-cancel-" + entry.key)
                case .done:
                    Menu {
                        Button("Remove from This Device", systemImage: "trash", role: .destructive) {
                            Task { await downloads.remove(entry.key) }
                        }
                    } label: {
                        glyph("checkmark.circle.fill")
                    }
                    .accessibilityLabel("Downloaded, \(heading)")
                    .accessibilityIdentifier("device-kept-" + entry.key)
                }
            } else if entry.inDrive, downloads.enabled {
                Button { downloads.start(entry) } label: { glyph("arrow.down.circle") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Download \(heading) to this iPhone")
                    .accessibilityIdentifier("device-get-" + entry.key)
            }
        }
    }

    private func glyph(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 20, weight: .medium))
            .foregroundStyle(Palette.text)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    // How much has arrived, around a stop mark.
    private func ring(_ fraction: Double?) -> some View {
        ZStack {
            Circle().stroke(Palette.text.opacity(0.25), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: max(fraction ?? 0, 0.04))
                .stroke(Palette.text, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            RoundedRectangle(cornerRadius: 2).fill(Palette.text).frame(width: 8, height: 8)
        }
        .frame(width: 24, height: 24)
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
    }
}

// Shown once after sign-in when this phone has guest history.
struct GuestOfferCard: View {
    @Environment(Deck.self) private var deck
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add this iPhone's history?")
                .font(.deck(17, .semibold, relativeTo: .headline))
                .foregroundStyle(Palette.text)
            Text("Your guest list and progress can join your account. Nothing in your account is replaced.")
                .font(.deck(14, relativeTo: .subheadline))
                .foregroundStyle(Palette.dim)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button {
                    busy = true
                    Task {
                        await deck.library.addGuestToAccount()
                        busy = false
                    }
                } label: {
                    if busy { ProgressView().tint(Palette.onLamp) } else { Text("Add") }
                }
                .buttonStyle(LampButtonStyle())
                .disabled(busy)
                .accessibilityIdentifier("guest-add")
                Button("Keep separate") { deck.library.keepGuestSeparate() }
                    .buttonStyle(QuietButtonStyle())
                    .disabled(busy)
                    .accessibilityIdentifier("guest-keep")
            }
        }
        .padding(16)
        .background(Palette.panel, in: .rect(cornerRadius: Palette.large))
        .overlay(RoundedRectangle(cornerRadius: Palette.large).strokeBorder(Palette.strongLine))
    }
}

struct LibraryView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case saved, watching, history, drive
        var id: String { rawValue }
        var label: String {
            switch self {
            case .saved: return "Saved"
            case .watching: return "Continue"
            case .history: return "History"
            case .drive: return "Drive"
            }
        }
        var stack: Stack? {
            switch self {
            case .saved: return .watchLater
            case .watching: return .continueWatching
            case .history: return .history
            case .drive: return nil
            }
        }
        var empty: String {
            switch self {
            case .saved: return "No saved titles"
            case .watching: return "Nothing to resume"
            case .history: return "No watch history"
            case .drive: return "Nothing in Drive"
            }
        }
        var removal: String {
            switch self {
            case .saved: return "Remove from Saved"
            case .watching: return "Remove from Continue"
            case .history: return "Remove from History"
            case .drive: return "Remove"
            }
        }
    }

    @Environment(Deck.self) private var deck
    @State private var mode = Mode.saved
    @State private var clearing = false
    private var library: Library { deck.library }
    private var polling: Bool { mode == .drive && library.imports.contains(where: \.active) }

    var body: some View {
        VStack(spacing: 0) {
            DeckHeader(title: "My Stuff")
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(Mode.allCases) { choice in
                        Chip(title: choice.label, selected: mode == choice) { mode = choice }
                            .accessibilityIdentifier("stuff-" + choice.rawValue)
                    }
                }
                .padding(.horizontal, Palette.gutter)
                .padding(.bottom, 8)
            }
            .scrollIndicators(.hidden)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    scope
                    if library.guestOffer { GuestOfferCard().padding(.horizontal, Palette.gutter) }
                    if let stack = mode.stack { shelf(stack) } else { drive }
                }
                .padding(.top, 4)
                .padding(.bottom, 110)
            }
            .refreshable {
                await library.refresh()
                await deck.downloads.fetchShared()
            }
        }
        .background(Palette.canvas)
        .toolbar(.hidden, for: .navigationBar)
        .confirmationDialog("Clear \(mode.label)?", isPresented: $clearing, titleVisibility: .visible) {
            Button("Clear \(mode.label)", role: .destructive) {
                if let stack = mode.stack { Task { await library.clear(stack) } }
            }
            Button("Cancel", role: .cancel) {}
        }
        .task(id: mode) {
            if mode == .drive { await reloadDrive() }
        }
        .task(id: polling) {
            // Requests in progress are checked again until they settle.
            while !Task.isCancelled, polling {
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
                await reloadDrive()
            }
        }
    }

    // The shared Drive and this phone's own requests, asked for together.
    private func reloadDrive() async {
        await deck.downloads.fetchShared()
        await library.fetchImports()
    }

    private var scope: some View {
        let signedIn = library.account != nil
        let working = signedIn && (library.syncing || library.restoring)
        let words: String
        var symbol = signedIn ? "checkmark.icloud" : "iphone"
        if mode == .drive {
            // The Drive is the same for everyone. With no way to reach it,
            // the page holds only what is on this iPhone.
            let away = deck.downloads.listing == .failed
            words = away ? "On this iPhone" : "FilmDeck Drive"
            symbol = away ? "iphone" : "externaldrive"
        } else if let name = library.account?.username {
            words = working ? "Syncing with \(name)" : "Synced with \(name)"
        } else {
            words = "On this iPhone"
        }
        return HStack(spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(Palette.mute)
                .accessibilityHidden(true)
            Text(words)
                .font(.deck(13, .medium, relativeTo: .footnote))
                .foregroundStyle(Palette.mute)
                .lineLimit(1)
                .accessibilityIdentifier("stuff-scope")
            Spacer(minLength: 8)
            if let stack = mode.stack, !library.data[stack].isEmpty {
                Button("Clear") { clearing = true }
                    .buttonStyle(PillButtonStyle())
                    .accessibilityLabel("Clear \(mode.label)")
                    .accessibilityIdentifier("stuff-clear")
            }
        }
        .frame(minHeight: 44)
        .padding(.horizontal, Palette.gutter)
    }

    @ViewBuilder private func shelf(_ stack: Stack) -> some View {
        let records = library.data[stack]
        if records.isEmpty {
            if library.restoring && library.account != nil {
                ProgressView().tint(Palette.dim).frame(maxWidth: .infinity, minHeight: 160)
            } else {
                StateNotice(title: mode.empty, symbol: mode == .saved ? "bookmark" : "film.stack")
            }
        } else {
            ForEach(records) { record in
                row(record, stack)
            }
        }
    }

    // What the Drive holds to play, with the copy each has on this iPhone,
    // and then this phone's own requests that are not ready yet.
    @ViewBuilder private var drive: some View {
        let downloads = deck.downloads
        let held = downloads.library(imports: library.imports)
        let requests = library.imports.filter { !$0.ready }
        let away = library.importsFailed || downloads.listing == .failed
        if away {
            RetryNotice(text: "Drive is unavailable.") { Task { await reloadDrive() } }
        }
        if held.isEmpty && requests.isEmpty && !away {
            if downloads.listing == .unknown {
                ProgressView().tint(Palette.dim).frame(maxWidth: .infinity, minHeight: 160)
            } else {
                StateNotice(title: mode.empty, symbol: "externaldrive")
            }
        }
        ForEach(held) { entry in
            heldRow(entry)
        }
        if !requests.isEmpty {
            if !held.isEmpty {
                Text("Requests")
                    .font(.deck(13, .semibold, relativeTo: .footnote))
                    .foregroundStyle(Palette.mute)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, Palette.gutter)
                    .padding(.top, 8)
            }
            ForEach(requests) { item in
                driveRow(item)
            }
        }
    }

    private func facts(_ record: Record, _ item: Selection, _ stack: Stack) -> String {
        switch stack {
        case .watchLater:
            return item.film.caption
        case .continueWatching:
            return ContinueCard.caption(record, label: item.label)
        case .history:
            var parts: [String] = []
            if !item.label.isEmpty { parts.append(item.label) }
            if let stamp = record.ts, stamp > 0 {
                parts.append(Date(timeIntervalSince1970: stamp / 1000).formatted(date: .abbreviated, time: .omitted))
            }
            return parts.isEmpty ? item.film.caption : parts.joined(separator: " \u{00B7} ")
        }
    }

    private func row(_ record: Record, _ stack: Stack) -> some View {
        let item = deck.selection(record)
        return HStack(spacing: 0) {
            TitleLink(item: item) { source in
                HStack(spacing: 14) {
                    Art(url: item.film.artwork(width: 220), fallback: item.film.alternatePoster, label: item.film.title)
                        .frame(width: 64, height: 96)
                        .clipShape(.rect(cornerRadius: Palette.small))
                        .titleSource(source, corner: Palette.small)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.film.title)
                            .font(.deck(16, .semibold, relativeTo: .headline))
                            .foregroundStyle(Palette.text)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(facts(record, item, stack))
                            .font(.deck(13, .medium, relativeTo: .footnote))
                            .foregroundStyle(Palette.mute)
                            .lineLimit(1)
                        if stack == .continueWatching, let progress = record.progress {
                            DeckProgress(value: progress).clipShape(Capsule()).padding(.top, 4)
                        }
                    }
                    Spacer(minLength: 0)
                    if stack == .continueWatching {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Palette.mute)
                            .frame(width: 36, height: 44)
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.heading)
            .accessibilityIdentifier("library-" + item.film.id)
            // A title in progress has no Play of its own here: the whole row
            // opens its page, where the episode can be changed before Resume.
            if stack != .continueWatching {
                Button { deck.play(item) } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Palette.text)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Play \(item.heading)")
                .accessibilityIdentifier("library-play-" + item.film.id)
            }
            Menu {
                Button(mode.removal, systemImage: "trash", role: .destructive) {
                    Task { await library.remove(record, from: stack) }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Palette.dim)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("More for \(item.film.title)")
            .accessibilityIdentifier("library-more-" + item.film.id)
        }
        .padding(.leading, Palette.gutter)
        .padding(.trailing, 8)
    }

    // One film or episode the Drive holds, or one kept on this iPhone.
    private func heldRow(_ entry: DriveEntry) -> some View {
        let selection = deck.selection(entry)
        let local = deck.downloads.entry(entry.key)
        let words = local?.label ?? entry.size.map { Bytes.text($0) } ?? "Ready to play"
        let playable = entry.inDrive || local?.stage == .done
        return HStack(spacing: 2) {
            TitleLink(item: selection) { source in
                HStack(spacing: 14) {
                    Art(url: selection.film.artwork(width: 220), fallback: selection.film.alternatePoster,
                        label: selection.film.title)
                        .frame(width: 64, height: 96)
                        .clipShape(.rect(cornerRadius: Palette.small))
                        .titleSource(source, corner: Palette.small)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(selection.heading)
                            .font(.deck(16, .semibold, relativeTo: .headline))
                            .foregroundStyle(Palette.text)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(words)
                            .font(.deck(13, .medium, relativeTo: .footnote))
                            .foregroundStyle(local?.stage == .stopped ? Palette.alert : Palette.mute)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        if let fraction = local?.fraction {
                            DeckProgress(value: fraction).clipShape(Capsule()).padding(.top, 4)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(selection.heading + ", " + words)
            .accessibilityIdentifier("drive-" + entry.key)
            if playable {
                Button { deck.play(selection) } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Palette.text)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Play \(selection.heading)")
                .accessibilityIdentifier("drive-play-" + entry.key)
            }
            DeviceActions(entry: entry)
        }
        .padding(.leading, Palette.gutter)
        .padding(.trailing, 10)
    }

    private func driveRow(_ item: DriveItem) -> some View {
        let selection = item.selection(known: deck.titles)
        return HStack(spacing: 6) {
            TitleLink(item: selection) { source in
                HStack(spacing: 14) {
                    Art(url: selection.film.artwork(width: 220), fallback: selection.film.alternatePoster,
                        label: selection.film.title)
                        .frame(width: 64, height: 96)
                        .clipShape(.rect(cornerRadius: Palette.small))
                        .titleSource(source, corner: Palette.small)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(selection.heading)
                            .font(.deck(16, .semibold, relativeTo: .headline))
                            .foregroundStyle(Palette.text)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(item.stateLabel)
                            .font(.deck(13, .medium, relativeTo: .footnote))
                            .foregroundStyle(item.failed ? Palette.alert : Palette.mute)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        if let fraction = item.fraction {
                            DeckProgress(value: fraction).clipShape(Capsule()).padding(.top, 4)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(selection.heading + ", " + item.stateLabel)
            .accessibilityIdentifier("drive-" + item.mediaKey)
            DriveActions(item: item, selection: selection)
        }
        .padding(.leading, Palette.gutter)
        .padding(.trailing, 10)
    }
}
