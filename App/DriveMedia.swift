import AVFoundation
import Foundation
import UniformTypeIdentifiers

// FilmDeck's own Drive media answers only bounded byte ranges: one request
// gets at most 8 MiB, and a request with no range gets nothing. AVFoundation
// asks for everything to the end of the file, so it cannot read that address
// itself. This loader stands between them and fetches the file in small exact
// ranges, checking every answer before handing it on.

// One answered range: where it starts and ends, and how long the file is.
struct MediaSpan: Equatable {
    let first: Int64
    let last: Int64
    let total: Int64
    var count: Int64 { last - first + 1 }
}

enum MediaRange {
    static let scheme = "filmdeck-media"
    // Well under the service limit, so a range is never cut short.
    static let step: Int64 = 2 * 1_048_576
    // Seconds of film loaded past the current moment that count as plenty.
    static let enough: Double = 150

    // Reads "bytes 0-1/1991346871". Anything else is refused.
    static func parse(_ header: String?) -> MediaSpan? {
        guard let header,
              header.range(of: #"^bytes \d{1,15}-\d{1,15}/\d{1,15}\z"#, options: .regularExpression) != nil
        else { return nil }
        let numbers = header.dropFirst(6).split(whereSeparator: { $0 == "-" || $0 == "/" }).compactMap { Int64($0) }
        guard numbers.count == 3, numbers[0] <= numbers[1], numbers[1] < numbers[2] else { return nil }
        return MediaSpan(first: numbers[0], last: numbers[1], total: numbers[2])
    }

    // The next range to ask for, starting at `offset` and never reaching `end`.
    static func next(from offset: Int64, to end: Int64) -> ClosedRange<Int64>? {
        guard offset >= 0, offset < end else { return nil }
        return offset...(min(offset + step, end) - 1)
    }

    // Where a request stops: at its own length, or at the end of the file.
    static func end(offset: Int64, length: Int, toEnd: Bool, total: Int64) -> Int64 {
        toEnd ? total : min(offset + Int64(max(length, 0)), total)
    }

    // Only FilmDeck's own Drive media goes through the loader.
    static func handles(_ url: URL) -> Bool {
        guard Site.firstParty(url) else { return false }
        return url.path.hasPrefix("/api/v1/shared-media/") || url.path.hasPrefix("/api/v1/private-media/")
    }

    // The private copy needs the account session. The shared copy does not.
    static func needsSession(_ url: URL) -> Bool { url.path.hasPrefix("/api/v1/private-media/") }

    // The same address under the loader's own scheme, and back. Nothing else
    // about it changes, so the service sees exactly the address it gave out.
    static func stand(for url: URL) -> URL? { swap(url, to: scheme) }

    static func source(for stand: URL) -> URL? {
        guard stand.scheme == scheme, let url = swap(stand, to: "https"), handles(url) else { return nil }
        return url
    }

    private static func swap(_ url: URL, to scheme: String) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = scheme
        return parts.url
    }

    // The media type as the service names it, without parameters.
    static func kind(_ header: String?) -> String? {
        header?.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
    }
}

// Why a range could not be used. The code is short and safe to log.
struct MediaFault: Error, Equatable {
    let code: String
}

final class DriveLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private struct Wanted: @unchecked Sendable {
        let request: AVAssetResourceLoadingRequest
    }

    private let transport: any Transport
    private let cookie: String?
    // Seconds of film the player has loaded past the current moment.
    private let ahead: (@Sendable () async -> Double)?
    private let queue = DispatchQueue(label: "xyz.navideck.filmdeck.media")
    private let lock = NSLock()
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var total: Int64?
    private var problem: String?

    init(transport: any Transport, cookie: String?, ahead: (@Sendable () async -> Double)? = nil) {
        self.transport = transport
        self.cookie = cookie
        self.ahead = ahead
    }

    // The first thing that went wrong, as a code such as "native-media-status-416".
    var failure: String? { lock.withLock { self.problem } }

    // The asset holds this loader weakly, so the player keeps it.
    func asset(for url: URL) -> AVURLAsset? {
        guard MediaRange.handles(url), let stand = MediaRange.stand(for: url) else { return nil }
        let asset = AVURLAsset(url: stand)
        asset.resourceLoader.setDelegate(self, queue: queue)
        return asset
    }

    func cancel() {
        let running = lock.withLock { () -> [Task<Void, Never>] in
            let all = Array(tasks.values)
            tasks = [:]
            return all
        }
        running.forEach { $0.cancel() }
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        guard let stand = loadingRequest.request.url, let url = MediaRange.source(for: stand) else { return false }
        let wanted = Wanted(request: loadingRequest)
        let key = ObjectIdentifier(loadingRequest)
        // Listed under the lock, so a request that ends at once is still forgotten.
        lock.withLock {
            tasks[key] = Task { [weak self] in
                guard let self else { return }
                await self.serve(wanted, from: url)
                self.forget(key)
            }
        }
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        let key = ObjectIdentifier(loadingRequest)
        let task = lock.withLock { tasks.removeValue(forKey: key) }
        task?.cancel()
    }

    private func forget(_ key: ObjectIdentifier) {
        lock.withLock { tasks[key] = nil }
    }

    private func note(_ code: String) {
        lock.withLock { if self.problem == nil { self.problem = "native-media-" + code } }
    }

    private func serve(_ wanted: Wanted, from url: URL) async {
        let request = wanted.request
        do {
            // The first bytes fetched to learn the file's length are kept for the data that follows.
            var head: (data: Data, span: MediaSpan)?
            if let info = request.contentInformationRequest {
                if lock.withLock({ self.total }) == nil { head = try await fetch(url, 0...1) }
                let size = try await length(of: url)
                info.contentType = UTType.mpeg4Movie.identifier
                info.contentLength = size
                info.isByteRangeAccessSupported = true
            }
            if let data = request.dataRequest {
                let size = try await length(of: url)
                let end = MediaRange.end(offset: data.requestedOffset, length: data.requestedLength,
                                         toEnd: data.requestsAllDataToEndOfResource, total: size)
                var offset = data.currentOffset
                var sent = false
                while let range = MediaRange.next(from: offset, to: end) {
                    // The first range of a request always goes at once.
                    if sent { try await rest() }
                    let piece: (data: Data, span: MediaSpan)
                    if let ready = head, ready.span.first == range.lowerBound, ready.span.last <= range.upperBound {
                        piece = ready
                        head = nil
                    } else {
                        piece = try await fetch(url, range)
                    }
                    try Task.checkCancellation()
                    if request.isCancelled { return }
                    data.respond(with: piece.data)
                    sent = true
                    offset = piece.span.last + 1
                }
            }
            try Task.checkCancellation()
            if !request.isCancelled { request.finishLoading() }
        } catch is CancellationError {
            // The player no longer wants this range.
        } catch {
            let code = (error as? MediaFault)?.code ?? "other"
            note(code)
            if !request.isCancelled {
                request.finishLoading(with: NSError(domain: "FilmDeckMedia", code: 1,
                                                    userInfo: [NSLocalizedDescriptionKey: code]))
            }
        }
    }

    // Waits while plenty of the film is already loaded, so a long film is not
    // fetched whole the moment it opens. The wait is short and bounded, so a
    // range the player turns out to need is never held back for long.
    func rest() async throws {
        guard let ahead else { return }
        var waited = 0
        while waited < 60 {
            let loaded = await ahead()
            if loaded <= MediaRange.enough { return }
            try await Task.sleep(for: .milliseconds(500))
            waited += 1
        }
    }

    // The file's length comes from the first answered range and never changes.
    private func length(of url: URL) async throws -> Int64 {
        if let known = lock.withLock({ self.total }) { return known }
        return try await fetch(url, 0...1).span.total
    }

    // One checked range. Open to tests, which cannot build a player request.
    func fetch(_ url: URL, _ range: ClosedRange<Int64>) async throws -> (data: Data, span: MediaSpan) {
        try Task.checkCancellation()
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 20
        request.httpShouldHandleCookies = false
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let cookie, MediaRange.needsSession(url) { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            throw MediaFault(code: "network\((error as NSError).code)")
        }
        guard response.statusCode == 206 else { throw MediaFault(code: "status-\(response.statusCode)") }
        guard MediaRange.kind(response.value(forHTTPHeaderField: "Content-Type")) == "video/mp4" else {
            throw MediaFault(code: "type")
        }
        guard let span = MediaRange.parse(response.value(forHTTPHeaderField: "Content-Range")),
              span.first == range.lowerBound, span.last <= range.upperBound,
              Int64(data.count) == span.count else {
            throw MediaFault(code: "range")
        }
        let changed = lock.withLock { () -> Bool in
            if let known = self.total { return known != span.total }
            self.total = span.total
            return false
        }
        if changed { throw MediaFault(code: "changed") }
        return (data, span)
    }
}
