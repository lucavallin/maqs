import Foundation
internal import Synchronization

/// The tiles of the still picture being drawn, one picture at a time in the process.
///
/// MapLibre gives up a still picture when one of its requests fails, and starts from what its cache holds without asking
/// for a newer copy first. So a picture's style ends its URLs in ``mark``, which tells them from a map's and gives them their
/// own rows in MapLibre's cache, and the gateway's answers to them are changed here: a tile that cannot be had
/// becomes an empty one that counts as missing, and every answer says it must be asked for again once it has expired.
final class SnapshotTiles: Sendable {
    static let shared = SnapshotTiles()
    /// What the URLs of a picture end in. A fragment is never sent to a server, and the gateway takes it off before it
    /// looks at the URL.
    static let mark = "#maqs-snapshot"

    private struct State {
        /// The number of the latest picture.
        var picture = 0
        var missing = 0
        /// Whether the picture waits for the network no more.
        var isLate = false
        /// The picture's requests that went to the network.
        var tasks: [URLSessionDataTask] = []
        var requests = SnapshotRequests()
    }

    private let state = Mutex(State())

    /// Starts the count of a new picture; tiles of an earlier one that still come in no longer count.
    func begin() {
        state.withLock { $0 = State(picture: $0.picture + 1) }
    }

    /// Ends the wait for the network: the tiles still on their way, and every later one the network would have to
    /// answer, come from what is on the phone, or are missing.
    func stopWaiting() {
        let tasks = state.withLock { state in
            state.isLate = true
            defer { state.tasks = [] }
            return state.tasks
        }
        for task in tasks { task.cancel() }
    }

    /// How many tiles the picture is missing.
    var missing: Int { state.withLock { $0.missing } }

    /// The picture's requests so far, tiles and glyphs.
    var requests: SnapshotRequests { state.withLock { $0.requests } }

    /// Counts `request`, a tile or glyphs, and gives the number of its picture; nil when a map asks.
    func asked(_ request: URLRequest) -> Int? {
        guard request.url?.absoluteString.hasSuffix(Self.mark) == true else { return nil }
        return state.withLock { state in
            state.requests.asked += 1
            return state.picture
        }
    }

    /// Counts the answer to a request of `picture`.
    func answered(_ picture: Int) {
        state.withLock { state in
            guard state.picture == picture else { return }
            state.requests.answered += 1
            state.requests.lastAnswer = .now
        }
    }

    /// The tile `request` asks for on a picture; nil when a map asks.
    ///
    /// It counts for the picture being drawn now. A request of an earlier picture that is only starting to load, after
    /// that one was given up, would count for this one too, which then says it is not complete when it is: the safe side.
    /// The picture's number can't be in the URL, because MapLibre keeps tiles by URL and none would be found again.
    func tile(for request: URLRequest) -> SnapshotTile? {
        guard let unmarked = Self.unmarked(request) else { return nil }
        return SnapshotTile(request: unmarked, picture: state.withLock { $0.picture })
    }

    /// `request` without the mark; nil when it has none.
    static func unmarked(_ request: URLRequest) -> URLRequest? {
        guard let url = request.url?.absoluteString, url.hasSuffix(mark) else { return nil }
        var request = request
        request.url = URL(string: String(url.dropLast(mark.count)))
        return request
    }

    fileprivate func miss(_ tile: SnapshotTile) {
        state.withLock { if $0.picture == tile.picture { $0.missing += 1 } }
    }

    /// Whether the picture `tile` belongs to waits for the network no more. An earlier picture has been given up or
    /// drawn, so nobody waits for its tiles.
    fileprivate func isLate(_ tile: SnapshotTile) -> Bool {
        state.withLock { $0.isLate || $0.picture != tile.picture }
    }

    fileprivate func wait(for task: URLSessionDataTask, of tile: SnapshotTile) {
        let isLate = state.withLock { state in
            guard state.picture == tile.picture, !state.isLate else { return true }
            state.tasks.append(task)
            return false
        }
        if isLate { task.cancel() }
    }
}

/// How many requests a still picture sent and got an answer to, for the log.
struct SnapshotRequests: Sendable {
    var asked = 0
    var answered = 0
    var lastAnswer: ContinuousClock.Instant?
}

/// One tile a still picture asks for.
struct SnapshotTile: Sendable {
    /// MapLibre's request without the mark.
    let request: URLRequest
    fileprivate let picture: Int

    /// What MapLibre is told instead of `answer`. A tile, or the word of an installed region or the provider that there
    /// is none (204, and the provider's 404), goes on as it is. When neither could be had, MapLibre keeps the copy it
    /// asked about when that is a tile of the provider's, as a map does, or gets an empty tile that counts as missing. No
    /// other copy stands in: it is an empty tile, or one from a pack that may be gone.
    ///
    /// An empty answer goes on with ``TileTag/unconfirmed`` in place of the provider's tag, so that no 304 confirms it:
    /// MapLibre has nothing to draw for a 304 to an empty copy and waits until the picture's time is up. A tile that came
    /// without a tag and a date goes on with ``TileTag/provided``: MapLibre would ask about its copy as if it had none.
    func answer(_ answer: TileAnswer) -> TileAnswer {
        if case .response(let response, let body) = answer,
           (200..<300).contains(response.statusCode) || [304, 404].contains(response.statusCode) {
            return Self.askedAgain(response.statusCode, response, body, tag: Self.tag(response, body)) ?? answer
        }
        let hasCopy = TileTag.hasProvidersTile(request)
        if !hasCopy { SnapshotTiles.shared.miss(self) }
        guard let url = request.url,
              let none = HTTPURLResponse(url: url, statusCode: 204, httpVersion: "HTTP/1.1", headerFields: [:])
        else { return answer }
        return Self.askedAgain(hasCopy ? 304 : 204, none, Data(), tag: hasCopy ? nil : TileTag.unconfirmed) ?? answer
    }

    /// The tag that takes the place of the answer's own; nil when that one stays.
    private static func tag(_ response: HTTPURLResponse, _ body: Data) -> String? {
        if response.statusCode == 304 { return nil }
        if response.statusCode == 404 || body.isEmpty { return TileTag.unconfirmed }
        let hasValidator = ["ETag", "Last-Modified"].contains { response.value(forHTTPHeaderField: $0) != nil }
        return hasValidator ? nil : TileTag.provided
    }

    /// Whether the picture no longer waits for the network.
    var isLate: Bool { SnapshotTiles.shared.isLate(self) }

    /// The gateway sent the tile to the network with `task`.
    func isWaiting(for task: URLSessionDataTask) {
        SnapshotTiles.shared.wait(for: task, of: self)
    }

    /// `response` with `must-revalidate`: MapLibre then asks before it uses its copy of an expired tile, and what the
    /// gateway answers itself has no expiry. Without it a picture never finishes when the tile it started from is
    /// followed by an empty answer, as after a region was removed.
    private static func askedAgain(_ status: Int, _ response: HTTPURLResponse, _ body: Data, tag: String?) -> TileAnswer? {
        let replaced = tag == nil ? ["cache-control"] : ["cache-control", "etag"]
        var headers = tag.map { ["ETag": $0] } ?? [:]
        for case let (name as String, value as String) in response.allHeaderFields where !replaced.contains(name.lowercased()) {
            headers[name] = value
        }
        let old = response.value(forHTTPHeaderField: "Cache-Control")
        headers["Cache-Control"] = [old, "must-revalidate"].compactMap(\.self).joined(separator: ", ")
        guard let url = response.url,
              let changed = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)
        else { return nil }
        return .response(changed, body)
    }
}

/// The bundled glyphs as a still picture asks for them. MapLibre gives up a picture when a glyph file is missing, where
/// a map leaves out the letters, and the bundled files hold only some ranges, no Cyrillic for example. So a picture
/// asks the gateway, which answers a missing file as an empty one.
enum SnapshotGlyphs {
    private static let prefix = "https://\(TileTemplates.reservedHost)/glyphs/"
    /// The glyph URL template of a picture's style.
    static let template = prefix + "{fontstack}/{range}.pbf" + SnapshotTiles.mark

    /// Whether `request` asks for a picture's glyphs.
    static func isGlyphs(_ request: URLRequest) -> Bool {
        guard let url = request.url?.absoluteString else { return false }
        return url.hasPrefix(prefix) && url.hasSuffix(SnapshotTiles.mark)
    }

    /// The bundled file `request` names, or 204 when there is none; nil when it does not ask for a picture's glyphs.
    static func answer(to request: URLRequest) -> TileAnswer? {
        guard isGlyphs(request), let url = request.url else { return nil }
        // The font stack comes from the app's style: only a plain file of a plain folder is read.
        let names = url.pathComponents.suffix(2)
        let isPlain = url.pathComponents.count == 4 && !names.contains { $0.contains("/") || $0.hasPrefix(".") }
        let file = BundledAssets.directory.appending(path: "glyphs/" + names.joined(separator: "/"))
        let glyphs = isPlain ? try? Data(contentsOf: file) : nil
        guard let response = HTTPURLResponse(url: url, statusCode: glyphs == nil ? 204 : 200, httpVersion: "HTTP/1.1",
                                             headerFields: ["Cache-Control": "must-revalidate"])
        else { return .failure(URLError(.badURL)) }
        return .response(response, glyphs ?? Data())
    }
}
