import Foundation

/// Joining a recording's parts after a crash (pure enough to test: tests/crashjoin). A join rewrites the whole
/// recording on the same disk, so it waits until no output runs and there is room for the joined copy.
/// Parts are only discarded (Trash) once the joined file holds about all their bytes.
enum CrashJoin {
    enum Decision: Equatable { case now, waitForOutputs, notEnoughSpace }

    static func decide(partsBytes: Int64, freeBytes: Int64, outputsRunning: Bool) -> Decision {
        if outputsRunning { return .waitForOutputs }
        return freeBytes > partsBytes + partsBytes / 10 ? .now : .notEnoughSpace
    }

    static func bytes(_ path: String) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: path)[.size]) as? NSNumber)?.int64Value ?? 0
    }

    /// `concat` writes the parts into `tmp` and returns an error text (nil = done). Returns false when the parts
    /// were kept apart.
    static func join(_ chain: [String], concat: ([String], String) -> String?,
                     discard: (String) -> Void, log: (String) -> Void) -> Bool {
        let fm = FileManager.default
        let parts = chain.filter { fm.fileExists(atPath: $0) }
        guard parts.count > 1, let first = parts.first else { return parts.count == 1 }
        let ext = (first as NSString).pathExtension
        let tmp = ((first as NSString).deletingPathExtension) + ".joining." + ext
        try? fm.removeItem(atPath: tmp)
        if let err = concat(parts, tmp) {
            log("Joining recording parts failed: \(err)")
            try? fm.removeItem(atPath: tmp)
            return false
        }
        // check: the joined file holds (about) all the parts' bytes before anything is thrown away
        let total = parts.reduce(Int64(0)) { $0 + bytes($1) }
        guard bytes(tmp) > total * 95 / 100 else {
            log("Joined recording too small (\(bytes(tmp)) of \(total) bytes): parts kept")
            try? fm.removeItem(atPath: tmp)
            return false
        }
        parts.forEach(discard)
        do { try fm.moveItem(atPath: tmp, toPath: first) } catch {
            log("Joined recording left as \((tmp as NSString).lastPathComponent): \(error.localizedDescription)")
            return true
        }
        return true
    }
}
