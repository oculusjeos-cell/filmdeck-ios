import Foundation
import Observation

// What is playing, the way the service names it. A kind sends only its own keys.
struct WatchMedia: Codable, Equatable {
    var type: String
    var imdb: String?
    var season: Int?
    var episode: Int?
    var group: String?
    var title: String?
    var channelId: String?

    init(_ item: Selection, group: String? = nil) {
        type = item.film.isSeries ? "series" : "movie"
        imdb = item.film.imdb
        if item.film.isSeries {
            season = item.season
            episode = item.episode
        }
        self.group = group
        let name = item.film.title
        if !name.isEmpty, name.utf16.count <= 240, name.unicodeScalars.allSatisfy({ $0.value >= 0x20 }) {
            title = name
        }
    }

    init(channel id: String) {
        type = "live"
        channelId = id
    }
}

// One receipt for the service: stretches of playing, in milliseconds from the
// moment the service opened the session. Once cut it never changes, so sending
// it twice is the same as sending it once.
struct WatchChunk: Codable, Equatable {
    let sequence: Int
    let intervals: [[Int]]
    let ended: Bool

    var measured: Int { intervals.reduce(0) { $0 + $1[1] - $1[0] } }
}

struct WatchSession: Codable, Equatable, Identifiable {
    let id: String
    let media: WatchMedia
    let startedAt: Int
    // When the service opened it, and how long receipts are still taken.
    var issuedAt: Int
    var submitUntil: Int
    // The last receipt cut.
    var sequence = 0
    // Receipts the service has not acknowledged yet, oldest first.
    var chunks: [WatchChunk] = []
    // The last receipt has been cut.
    var closed = false
}

// Turns looks at the player into the stretches the service credits. A stretch
// is only ever time the player was seen playing: a pause, a stall, or a gap
// between two looks ends it.
struct Tally: Equatable {
    // A receipt is cut once this much has been measured.
    var cut = 15_000
    // The most one receipt may hold.
    static let most = 30_000
    static let pairs = 30
    // Two looks further apart than this are not one stretch.
    static let gap = 3_000

    private(set) var done: [[Int]] = []
    private(set) var open: [Int]?
    // Nothing may start before this moment.
    private(set) var floor: Int

    init(floor: Int, cut: Int = 15_000) {
        self.floor = floor
        self.cut = cut
    }

    var measured: Int {
        done.reduce(0) { $0 + $1[1] - $1[0] } + (open.map { $0[1] - $0[0] } ?? 0)
    }
    var due: Bool { measured >= cut || done.count >= Self.pairs }
    var empty: Bool { done.isEmpty && (open.map { $0[1] == $0[0] } ?? true) }

    mutating func sample(at moment: Int, playing: Bool) {
        let at = max(moment, floor)
        guard playing else {
            close()
            return
        }
        guard var span = open else {
            open = [at, at]
            return
        }
        if at - span[1] > Self.gap {
            // The player was not watched over this gap, so it is not counted.
            close()
            open = [at, at]
            return
        }
        span[1] = at
        if span[1] - span[0] >= cut {
            done.append(span)
            floor = span[1]
            open = [at, at]
        } else {
            open = span
        }
    }

    // Ends the stretch in progress.
    mutating func close() {
        if let span = open, span[1] > span[0] {
            done.append(span)
            floor = span[1]
        }
        open = nil
    }

    // What one receipt can carry. A stretch still in progress goes on from where it was taken.
    mutating func take() -> [[Int]] {
        if let span = open, span[1] > span[0] {
            done.append(span)
            floor = span[1]
            open = [span[1], span[1]]
        }
        var out: [[Int]] = []
        var total = 0
        while let next = done.first, out.count < Self.pairs {
            let length = next[1] - next[0]
            if total + length > Self.most {
                if out.isEmpty { done.removeFirst() }
                break
            }
            out.append(next)
            total += length
            done.removeFirst()
        }
        return out
    }
}

// One player's line to the watch-time count. The player looks about once a
// second and says whether the picture is really playing.
@MainActor
final class WatchMeter {
    let id = UUID()
    let media: WatchMedia
    fileprivate let epoch: Int
    private weak var owner: WatchTime?

    fileprivate init(media: WatchMedia, epoch: Int, owner: WatchTime) {
        self.media = media
        self.epoch = epoch
        self.owner = owner
    }

    func sample(playing: Bool) { owner?.sample(self, playing: playing) }
    func finish() { owner?.finish(self) }
}

// Measured watch time for the Loserboard. Only a signed-in account is counted,
// only while a picture is playing, and only from the moment the service has
// opened a session for it. Receipts wait on this iPhone until the service has
// them, each account's apart from every other's.
@MainActor @Observable
final class WatchTime {
    private struct Lease: Decodable {
        struct Session: Decodable {
            let id: String
            let issuedAt: Int
            let expiresAt: Int
            let submitUntil: Int
            let serverNow: Int
            let lastSequence: Int
            let lastEndMs: Int
            let active: Bool
            let closed: Bool
        }
        let session: Session
    }

    private struct Start: Encodable {
        let schema = 1
        let sessionId: String
        let startedAt: Int
        let media: WatchMedia
    }

    private struct Receipt: Encodable {
        let schema = 1
        let sequence: Int
        let intervals: [[Int]]
        let ended: Bool
    }

    private struct Credit: Decodable {
        var creditedMs: Int?
        var replay: Bool?
        var active: Bool?
        var totalMs: Int?
    }

    private struct Saved: Codable {
        var version = 1
        var accounts: [String: [WatchSession]]
    }

    // The session being measured now.
    private struct Run {
        let session: String
        let anchor: ContinuousClock.Instant
        let base: Int
        let limit: Int
        var tally: Tally
        var playing = false
    }

    enum Standing: String { case idle, opening, counting, waiting, elsewhere, refused }

    // Milliseconds the service has credited since this account came in.
    private(set) var credited = 0
    // Milliseconds cut into receipts the service has not acknowledged yet.
    private(set) var pending = 0
    // Sessions asked for since launch. Test runs read it.
    private(set) var starts = 0
    private(set) var standing = Standing.idle
    // The account's whole count, as the service last gave it.
    private(set) var total: Int?

    @ObservationIgnored private let api: API
    @ObservationIgnored private let file: URL?
    @ObservationIgnored private var account: Account?
    @ObservationIgnored private var epoch = 0
    @ObservationIgnored private var sessions: [WatchSession] = []
    @ObservationIgnored private var stored: [String: [WatchSession]] = [:]
    @ObservationIgnored private var run: Run?
    @ObservationIgnored private var holder: UUID?
    @ObservationIgnored private var opening: String?
    @ObservationIgnored private var refused = false
    @ObservationIgnored private var tries = 0
    @ObservationIgnored private var nextTry: ContinuousClock.Instant?
    @ObservationIgnored private var holdUntil: ContinuousClock.Instant?
    @ObservationIgnored private var flushing = false
    @ObservationIgnored private var again = false
    @ObservationIgnored private var loop: Task<Void, Never>?
    // How much playing one receipt holds, and how often waiting ones are sent.
    @ObservationIgnored var cut = 15_000
    @ObservationIgnored var pace = Duration.seconds(15)
    @ObservationIgnored var now: () -> Int = { Int(Date().timeIntervalSince1970 * 1000) }

    static let sessionLimit = 64
    static let chunkLimit = 512
    static let sequenceLimit = 1_000

    init(api: API, file: URL? = nil) {
        self.api = api
        self.file = file
        guard let file, let bytes = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode(Saved.self, from: bytes), saved.version == 1 else { return }
        // What is too old to send is not kept, for any account.
        let moment = Int(Date().timeIntervalSince1970 * 1000)
        stored = saved.accounts.compactMapValues { kept -> [WatchSession]? in
            let live = kept.filter { moment <= $0.submitUntil }
            return live.isEmpty ? nil : live
        }
    }

    // One line for test runs.
    var words: String {
        "state=\(standing.rawValue) credited=\(credited) pending=\(pending) starts=\(starts) total=\(total.map(String.init) ?? "none")"
    }

    // What the account page says when watch time is not simply counting.
    var trouble: String? {
        switch standing {
        case .elsewhere: return "Watch time is active on another device."
        case .waiting: return pending > 0 ? "Watch time is saved here. Reconnect to sync it." : nil
        case .refused: return "Watch time is not counting for this title. Playback still works."
        case .idle, .opening, .counting: return nil
        }
    }

    // MARK: Account

    // Another account, or none. What the last one measured is closed and kept
    // for it alone: nothing of it is ever sent as anyone else.
    func follow(_ next: Account?) {
        guard next?.id != account?.id else { return }
        endRun()
        epoch += 1
        holder = nil
        opening = nil
        refused = false
        tries = 0
        nextTry = nil
        holdUntil = nil
        account = next
        credited = 0
        total = nil
        sessions = next.map { restore(stored[$0.id] ?? []) } ?? []
        persist()
        standing = .idle
        if next != nil { kick() }
    }

    // A deleted account's waiting receipts are dropped, never sent.
    func forget(_ id: String) {
        stored[id] = nil
        if account?.id == id { sessions = [] }
        persist()
    }

    // A session from an earlier launch cannot be measured again. Its last
    // receipt is cut so the service can close it, and one too old to send is dropped.
    private func restore(_ kept: [WatchSession]) -> [WatchSession] {
        let moment = now()
        return kept.compactMap { session -> WatchSession? in
            guard moment <= session.submitUntil else { return nil }
            var session = session
            if !session.closed {
                session.sequence += 1
                session.chunks.append(WatchChunk(sequence: session.sequence, intervals: [], ended: true))
                session.closed = true
            }
            return session.chunks.isEmpty ? nil : session
        }
    }

    // Before a sign-out: what has been measured is closed and sent while the
    // account can still be reached.
    func settle() async {
        endRun()
        holder = nil
        opening = nil
        await flush()
    }

    // MARK: Measuring

    func meter(_ media: WatchMedia) -> WatchMeter {
        WatchMeter(media: media, epoch: epoch, owner: self)
    }

    fileprivate func sample(_ meter: WatchMeter, playing: Bool) {
        // A guest is never counted, and a read-only run changes nothing.
        guard let account, meter.epoch == epoch, !api.readOnly else { return }
        if holder != meter.id {
            // A new player. What the last one measured is closed first.
            endRun()
            holder = meter.id
            opening = nil
            refused = false
            tries = 0
            nextTry = nil
            standing = .idle
        }
        guard !refused else { return }
        guard var live = run else {
            if playing, opening == nil, nextTry.map({ ContinuousClock.now >= $0 }) ?? true {
                begin(meter, account)
            }
            return
        }
        let moment = live.base + Self.milliseconds(ContinuousClock.now - live.anchor)
        let sequence = sessions.first { $0.id == live.session }?.sequence ?? Self.sequenceLimit
        if moment >= live.limit - 2_000 || sequence >= Self.sequenceLimit {
            // The session has run its length. The next look starts another.
            endRun()
            return
        }
        let was = live.playing
        live.tally.sample(at: moment, playing: playing)
        live.playing = playing
        run = live
        if live.tally.due || (was && !playing && !live.tally.empty) { cutChunk(last: false) }
    }

    fileprivate func finish(_ meter: WatchMeter) {
        guard holder == meter.id else { return }
        endRun()
        holder = nil
        opening = nil
        // That another device has the count stays on the account page until the next title plays.
        if standing != .waiting && standing != .elsewhere { standing = .idle }
    }

    // The app is leaving the front. What has been measured is cut and sent now.
    func rest() {
        guard var live = run else { return }
        live.tally.close()
        live.playing = false
        run = live
        if !live.tally.empty { cutChunk(last: false) }
    }

    // Back in front, or back in reach of the service.
    func wake() { kick() }

    private static func milliseconds(_ span: Duration) -> Int {
        let parts = span.components
        return Int(parts.seconds) * 1_000 + Int(parts.attoseconds / 1_000_000_000_000_000)
    }

    private func begin(_ meter: WatchMeter, _ account: Account) {
        let session = WatchSession(id: UUID().uuidString.lowercased(), media: meter.media, startedAt: now(),
                                   issuedAt: 0, submitUntil: 0)
        opening = session.id
        starts += 1
        standing = .opening
        let mark = epoch
        let owner = meter.id
        Task { [weak self] in await self?.open(session, meter: owner, account: account, mark: mark) }
    }

    private func open(_ session: WatchSession, meter: UUID, account: Account, mark: Int) async {
        do {
            let body = try JSONEncoder().encode(Start(sessionId: session.id, startedAt: session.startedAt,
                                                      media: session.media))
            let request = try await api.request("watch/sessions", method: "POST", body: body, account: account.id)
            let answer: Lease = try await api.json(request, accept: [200, 201])
            guard mark == epoch else { return }
            let lease = answer.session
            var kept = session
            kept.issuedAt = lease.issuedAt
            kept.submitUntil = lease.submitUntil
            kept.sequence = lease.lastSequence
            guard holder == meter, opening == session.id, lease.active, !lease.closed else {
                // The player closed while the session was on its way. It is
                // closed with nothing measured.
                if holder == meter, opening == session.id { opening = nil }
                if !lease.closed {
                    kept.sequence += 1
                    kept.chunks = [WatchChunk(sequence: kept.sequence, intervals: [], ended: true)]
                    kept.closed = true
                    sessions.append(kept)
                    persist()
                    kick()
                }
                return
            }
            opening = nil
            tries = 0
            sessions.append(kept)
            trim()
            let base = max(lease.serverNow - lease.issuedAt, 0)
            run = Run(session: kept.id, anchor: ContinuousClock.now, base: base,
                      limit: max(lease.expiresAt - lease.issuedAt, 0),
                      tally: Tally(floor: max(base, lease.lastEndMs), cut: cut))
            persist()
            standing = .counting
            schedule()
        } catch let error as APIError {
            guard mark == epoch, holder == meter, opening == session.id else { return }
            opening = nil
            tries += 1
            switch error.status {
            case 409, 410:
                // Another start got there first, or this one came too late. A new one is asked for.
                if tries >= 3 { refuse() } else { nextTry = ContinuousClock.now + .seconds(2) }
            case 429:
                nextTry = ContinuousClock.now + .seconds(min(max(error.retryAfter ?? 60, 15), 3_600))
                standing = .waiting
            case 500...599:
                nextTry = ContinuousClock.now + .seconds(20)
                standing = .waiting
            default:
                // Not signed in any more, a title the service does not count, or a read-only run.
                refuse()
            }
        } catch {
            // The service could not be reached. Time it never saw start is
            // never credited, so a new session is asked for once it answers.
            guard mark == epoch, holder == meter, opening == session.id else { return }
            opening = nil
            nextTry = ContinuousClock.now + .seconds(10)
            standing = .waiting
            schedule()
        }
    }

    private func refuse() {
        refused = true
        standing = .refused
    }

    // Cuts what has been measured into receipts. The last one closes the session.
    private func cutChunk(last: Bool) {
        guard var live = run, let index = sessions.firstIndex(where: { $0.id == live.session }) else { return }
        var session = sessions[index]
        if last { live.tally.close() }
        while true {
            let spans = live.tally.take()
            let final = last && live.tally.empty
            if spans.isEmpty && !final { break }
            session.sequence += 1
            session.chunks.append(WatchChunk(sequence: session.sequence, intervals: spans, ended: final))
            if final {
                session.closed = true
                break
            }
            if !last && !live.tally.due { break }
        }
        sessions[index] = session
        run = last ? nil : live
        if session.chunks.count >= Self.chunkLimit, !last {
            // Too much is waiting to be sent. Measuring stops until it has gone.
            endRun()
            refuse()
        }
        persist()
        kick()
    }

    private func endRun() {
        guard run != nil else { return }
        cutChunk(last: true)
        run = nil
    }

    // MARK: Sending

    private func kick() {
        guard account != nil, sessions.contains(where: { !$0.chunks.isEmpty }) else { return }
        schedule()
        Task { [weak self] in await self?.flush() }
    }

    // Sends waiting receipts again until none are left and nothing is being measured.
    private func schedule() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let pace = self?.pace else { return }
                try? await Task.sleep(for: pace)
                guard let self, !Task.isCancelled else { return }
                await self.flush()
                if self.run == nil, self.opening == nil, self.nextTry == nil,
                   !self.sessions.contains(where: { !$0.chunks.isEmpty }) {
                    self.loop = nil
                    return
                }
            }
        }
    }

    // Sends receipts oldest first, one session at a time and in order.
    func flush() async {
        guard let account, !api.readOnly else { return }
        if flushing {
            again = true
            return
        }
        if let holdUntil, ContinuousClock.now < holdUntil { return }
        flushing = true
        defer { flushing = false }
        let mark = epoch
        var writes = 0
        repeat {
            again = false
            while writes < 16 {
                guard let session = sessions.first(where: { !$0.chunks.isEmpty }), let chunk = session.chunks.first else { break }
                if now() > session.submitUntil {
                    drop(session.id)
                    continue
                }
                writes += 1
                do {
                    let body = try JSONEncoder().encode(Receipt(sequence: chunk.sequence, intervals: chunk.intervals,
                                                                ended: chunk.ended))
                    let request = try await api.request("watch/sessions/\(session.id)/chunks", method: "PUT", body: body,
                                                        account: account.id)
                    let answer: Credit = try await api.json(request)
                    guard mark == epoch else { return }
                    acknowledge(session.id, chunk, answer)
                } catch let error as APIError {
                    guard mark == epoch else { return }
                    switch error.status {
                    case 401 where error.code != "watch_session_revoked":
                        // Signed out somewhere. The receipts wait for the next sign-in.
                        standing = .waiting
                        return
                    case 429:
                        holdUntil = ContinuousClock.now + .seconds(min(max(error.retryAfter ?? 30, 5), 600))
                        return
                    case 500...599, 0:
                        if run == nil { standing = .waiting }
                        return
                    default:
                        // The service will not take this session's receipts: it was
                        // closed, revoked, or continued somewhere else.
                        if run?.session == session.id {
                            run = nil
                            refused = true
                            standing = .elsewhere
                        }
                        drop(session.id)
                    }
                } catch {
                    guard mark == epoch else { return }
                    if run == nil { standing = .waiting }
                    return
                }
            }
        } while again && writes < 16
        if mark == epoch, run == nil, opening == nil, standing == .waiting,
           !sessions.contains(where: { !$0.chunks.isEmpty }) {
            standing = .idle
        }
    }

    private func acknowledge(_ id: String, _ chunk: WatchChunk, _ answer: Credit) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[index].chunks.removeAll { $0.sequence == chunk.sequence }
        if answer.replay != true { credited += max(answer.creditedMs ?? 0, 0) }
        if let whole = answer.totalMs, whole >= 0 { total = whole }
        if answer.active == false, !chunk.ended, run?.session == id {
            // The account started watching somewhere else, and that device has the count now.
            run = nil
            refused = true
            standing = .elsewhere
            sessions.remove(at: index)
        } else if sessions[index].chunks.isEmpty, sessions[index].closed {
            sessions.remove(at: index)
        }
        persist()
    }

    private func drop(_ id: String) {
        sessions.removeAll { $0.id == id }
        persist()
    }

    // Keeps the newest sessions when too many are waiting.
    private func trim() {
        guard sessions.count > Self.sessionLimit else { return }
        let live = run?.session
        var extra = sessions.count - Self.sessionLimit
        sessions.removeAll { session in
            guard extra > 0, session.id != live else { return false }
            extra -= 1
            return true
        }
    }

    private func persist() {
        pending = sessions.reduce(0) { $0 + $1.chunks.reduce(0) { $0 + $1.measured } }
        if let account {
            let kept = sessions.filter { !$0.chunks.isEmpty || $0.id == run?.session }
            stored[account.id] = kept.isEmpty ? nil : kept
        }
        guard let file else { return }
        if stored.isEmpty {
            try? FileManager.default.removeItem(at: file)
        } else if let bytes = try? JSONEncoder().encode(Saved(accounts: stored)) {
            try? bytes.write(to: file, options: [.atomic])
        }
    }
}
