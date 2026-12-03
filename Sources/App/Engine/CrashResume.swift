import Foundation

/// Picks up where HongMix was after a crash. Every second it notes the media inputs' positions and the running
/// recordings (crash-resume.json in Application Support); a normal quit clears that. After a crash restart:
/// media inputs go back to their position (list item, playing or not), recordings continue in "<name>_part2…",
/// and when such a recording stops its parts are joined into the first file without re-encoding (the crash
/// itself is left out). Parts go to the Trash only after the joined file checks out.
enum CrashResume {
    struct Media: Codable { var position: Double; var playing: Bool; var item: Int }
    struct State: Codable {
        var media: [String: Media] = [:]            // input id
        var recordings: [String: [String]] = [:]    // record output id → this recording's files (first + parts)
        var joins: [[String]] = []                  // stopped recordings whose parts still have to be joined
        var alive: Double?                          // wall clock (s since 1970) HongMix last noted it was running
        var resumedAt: Double?                      // this run itself was a resume (wall clock)
    }
    static let url = FailoverChannel.url.deletingLastPathComponent().appendingPathComponent("crash-resume.json")
    private static var state: State = (try? JSONDecoder().decode(State.self, from: Data(contentsOf: url))) ?? State()
    private static let joinQueue = DispatchQueue(label: "HongMix.join", qos: .utility)
    private static var joining = false

    /// When the previous run last noted it was alive (read at launch, before this run writes).
    static let lastAlive = state.alive
    private static func save() { if let d = try? JSONEncoder().encode(state) { try? d.write(to: url, options: .atomic) } }

    /// Main thread, once a second.
    static func note(_ e: SwitcherEngine) {
        var m: [String: Media] = [:]
        for i in e.inputs where i.supportsTransport {
            m[i.id.uuidString] = Media(position: i.position, playing: i.playing, item: (i as? FFmpegInput)?.playlistIndex ?? 0)
        }
        var r: [String: [String]] = [:]
        for o in e.outputs where o.config.kind == .record && o.running && !o.lastFile.isEmpty {
            // a planned split (new file every N minutes) starts a new chain: only crash parts are joined
            r[o.id.uuidString] = o.crashChain.last == o.lastFile ? o.crashChain : [o.lastFile]
        }
        let now = Date().timeIntervalSince1970
        guard m.mapValues({ "\(Int($0.position * 10)) \($0.playing) \($0.item)" }) != state.media.mapValues({ "\(Int($0.position * 10)) \($0.playing) \($0.item)" })
              || r != state.recordings || now - (state.alive ?? 0) > 30 else { return }   // heartbeat for isFresh
        state.alive = now
        state.media = m
        state.recordings = r
        save()
    }

    /// Normal quit: nothing to pick up next time (joins still waiting stay).
    static func clearRun() {
        state.media = [:]
        state.recordings = [:]
        state.resumedAt = nil
        save()
    }

    /// After a crash restart, once the session is restored.
    static func resume(_ e: SwitcherEngine) {
        let s = state
        // one try only: if this media or recording crashes HongMix again, the next start does not repeat it
        state.media = [:]; state.recordings = [:]; state.alive = nil
        state.resumedAt = Date().timeIntervalSince1970
        save()
        if CrashCheck.isCrashLoop(resumedAt: s.resumedAt, lastAlive: s.alive) {
            AppLog.error("HongMix crashed again soon after resuming: media positions and recordings not resumed this time")
            return
        }
        for o in e.outputs where o.config.kind == .record {
            guard let chain = s.recordings[o.id.uuidString], !chain.isEmpty, !o.running else { continue }
            o.resumeChain = chain
            if let err = e.startOutput(o) { AppLog.error("Recording \(o.config.name) not resumed: \(err)") }
            else { AppLog.warn("Recording \(o.config.name) resumed after the crash in \((o.lastFile as NSString).lastPathComponent)") }
        }
        // media inputs: once they have opened, back to where they were
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            for i in e.inputs {
                guard let m = s.media[i.id.uuidString], i.supportsTransport else { continue }
                let seekBack = { i.seek(seconds: m.position); i.playing = m.playing }
                if let f = i as? FFmpegInput, f.playlist.indices.contains(m.item), f.playlistIndex != m.item {
                    f.selectItem(m.item, play: m.playing)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: seekBack)
                } else {
                    seekBack()
                }
                AppLog.info("Input \(i.name): back at \(String(format: "%.1f", m.position)) s after the crash")
            }
        }
    }

    /// A resumed recording stopped and its file is closed: join its parts.
    static func recordingStopped(_ chain: [String]) {
        guard chain.count > 1 else { return }
        state.joins.append(chain)
        save()
        runJoins()
    }

    /// Main thread: join waiting recordings one by one (also at launch: a quit may have cut a join short).
    static func runJoins() {
        guard !joining, let chain = state.joins.first else { return }
        joining = true
        joinQueue.async {
            let ok = join(chain)
            DispatchQueue.main.async {
                joining = false
                state.joins.removeAll { $0 == chain }
                save()
                if !ok { AppLog.error("Recording parts kept apart: \(chain.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "))") }
                runJoins()
            }
        }
    }

    private static func join(_ chain: [String]) -> Bool {
        let fm = FileManager.default
        let parts = chain.filter { fm.fileExists(atPath: $0) }
        guard parts.count > 1, let first = parts.first else { return parts.count == 1 }
        let ext = (first as NSString).pathExtension
        let tmp = ((first as NSString).deletingPathExtension) + ".joining." + ext
        try? fm.removeItem(atPath: tmp)
        var err = [CChar](repeating: 0, count: 256)
        let cParts = parts.map { strdup($0) }
        defer { cParts.forEach { free($0) } }
        let rc = cParts.map { UnsafePointer($0) }.withUnsafeBufferPointer {
            mc_concat_files($0.baseAddress, Int32(parts.count), tmp, &err, Int32(err.count))
        }
        guard rc == 0 else { AppLog.error("Joining recording parts failed: \(String(cString: err))"); try? fm.removeItem(atPath: tmp); return false }
        // check: the joined file holds (about) all the parts' bytes before anything is thrown away
        let size = { (p: String) -> Int64 in ((try? fm.attributesOfItem(atPath: p)[.size]) as? NSNumber)?.int64Value ?? 0 }
        let total = parts.reduce(Int64(0)) { $0 + size($1) }
        guard size(tmp) > total * 95 / 100 else {
            AppLog.error("Joined recording too small (\(size(tmp)) of \(total) bytes): parts kept")
            try? fm.removeItem(atPath: tmp)
            return false
        }
        for p in parts { try? fm.trashItem(at: URL(fileURLWithPath: p), resultingItemURL: nil) }
        do { try fm.moveItem(atPath: tmp, toPath: first) } catch {
            AppLog.error("Joined recording left as \((tmp as NSString).lastPathComponent): \(error.localizedDescription)")
            return true
        }
        AppLog.info("Recording parts joined into \((first as NSString).lastPathComponent) (parts in the Trash)")
        return true
    }
}
