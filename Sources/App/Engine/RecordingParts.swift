import Foundation

/// A recording that auto recovery (RecoveryModel) continued after a crash is "<name>.mov" + "<name>_part2.mov"…
/// Once it stops, its parts are joined into the first file without re-encoding (the crash itself is left out).
/// What still has to be joined is kept in recording-joins.json, so a quit in between only postpones it.
enum RecordingParts {
    private static var url: URL { RecoveryFiles.dir.appendingPathComponent("recording-joins.json") }
    private static var joins: [[String]] = (try? JSONDecoder().decode([[String]].self, from: Data(contentsOf: url))) ?? []
    private static let queue = DispatchQueue(label: "HongMix.join", qos: .utility)
    private static var joining = false
    /// Logged once per waiting join: not enough room for it.
    private static var warnedSpace: Set<String> = []

    private static func save() { if let d = try? JSONEncoder().encode(joins) { try? d.write(to: url, options: .atomic) } }

    /// Main thread: this recording's files so far (first + parts), for the live state.
    static func files(of o: OutputChannel) -> [String]? {
        guard o.config.kind == .record, o.running, !o.lastFile.isEmpty else { return nil }
        // a planned split (new file every N minutes) starts anew: only crash parts are joined
        return o.crashChain.last == o.lastFile ? o.crashChain : [o.lastFile]
    }

    /// Main thread: a continued recording stopped and its file is closed.
    static func stopped(_ chain: [String]) {
        guard chain.count > 1 else { return }
        joins.append(chain)
        save()
    }

    /// Main thread, once a second: joins waiting recordings one by one, but never while a recording or stream runs or is
    /// about to come back (a join rewrites the whole recording on the same disk), or without room for it.
    static func tick(_ e: SwitcherEngine) {
        guard !joining, let chain = joins.first, !RecoveryModel.shared.restoring else { return }
        let onAir = e.multiCorderOn || e.outputs.contains { $0.running && ($0.config.kind == .record || $0.config.kind == .stream) }
        guard !onAir else { return }
        joining = true
        queue.async {                                    // the disk is only asked here: one that hangs must not stop the app
            let parts = chain.filter { FileManager.default.fileExists(atPath: $0) }
            let bytes = parts.reduce(Int64(0)) { $0 + CrashJoin.bytes($1) }
            let dir = (chain[0] as NSString).deletingLastPathComponent
            let room = CrashJoin.decide(partsBytes: bytes, freeBytes: DiskSpace.freeBytes(at: dir) ?? 0, outputsRunning: false) == .now
            let ok = room && join(chain)
            DispatchQueue.main.async {
                joining = false
                if !room {
                    if warnedSpace.insert(chain[0]).inserted {
                        AppLog.warn("Recording parts of \((chain[0] as NSString).lastPathComponent) wait to be joined: not enough free space for the joined copy")
                    }
                    if joins.count > 1 { joins.append(joins.removeFirst()) }      // the next one may fit, or be on another disk
                    return
                }
                joins.removeAll { $0 == chain }
                save()
                if !ok { AppLog.error("Recording parts kept apart: \(chain.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "))") }
            }
        }
    }

    private static func join(_ chain: [String]) -> Bool {
        let ok = CrashJoin.join(chain, concat: { parts, tmp in
            var err = [CChar](repeating: 0, count: 256)
            let cParts = parts.map { strdup($0) }
            defer { cParts.forEach { free($0) } }
            let rc = cParts.map { UnsafePointer($0) }.withUnsafeBufferPointer {
                mc_concat_files($0.baseAddress, Int32(parts.count), tmp, &err, Int32(err.count))
            }
            return rc == 0 ? nil : String(cString: err)
        }, discard: { try? FileManager.default.trashItem(at: URL(fileURLWithPath: $0), resultingItemURL: nil) },
           log: { AppLog.error($0) })
        if ok { AppLog.info("Recording parts joined into \((chain[0] as NSString).lastPathComponent) (parts in the Trash)") }
        return ok
    }
}
