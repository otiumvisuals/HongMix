import Foundation

// MARK: - Clip Studio: markers on a recording file (pure logic, tests/clipstudio)
//
// While a recording runs (or afterwards) the operator scrubs the real recording file, puts markers on it
// (category 1–9, a note), marks clips (In / Out) and exports them, or exports the markers for an editor.
// Markers live next to the file as "<file>.markers.json", so they survive a crash and travel with the file.

struct ClipMarker: Codable, Identifiable, Equatable {
    var id = UUID()
    var time: Double                // seconds into the file
    var end: Double? = nil          // a clip (In / Out); nil = a single moment
    var category: Int               // 0…8 (keys 1–9)
    var note = ""
    var open: Bool? = nil           // an In / Out category's marker that has begun; its end is still to come

    var rev: Int? = nil             // counts this marker's changes: of two Macs' versions the most changed one wins

    var isOpen: Bool { open == true && end == nil }
    var isRange: Bool { (end ?? time) > time }
}

extension Array where Element == ClipMarker {
    /// An In / Out category's key: the first press begins a marker, the next one ends it. A press before the begin
    /// (scrubbed back) swaps them; one on the same frame changes nothing.
    mutating func toggleRange(category: Int, at t: Double, note: String = "") {
        guard let i = lastIndex(where: { $0.isOpen && $0.category == category }) else {
            append(ClipMarker(time: t, category: category, note: note, open: true))
            return
        }
        let a = self[i].time
        guard abs(t - a) >= 0.04 else { return }
        self[i].time = Swift.min(a, t); self[i].end = Swift.max(a, t); self[i].open = nil
        if !note.isEmpty { self[i].note = self[i].note.isEmpty ? note : self[i].note + " · " + note }
    }
}

/// The sidecar file: { "markers": [...], "deleted": [...] }. Two Macs can mark the same recording (one records, one
/// clips over a shared folder): nobody overwrites the file, both merge into it. Merging in any order, or again, gives
/// the same result, so a write lost to the other Mac's simply comes back with the next merge.
struct ClipMarkerFile: Codable, Equatable {
    var markers: [ClipMarker] = []
    var deleted: [UUID]? = nil

    static func url(for recording: URL) -> URL { URL(fileURLWithPath: recording.path + ".markers.json") }

    /// nil = no file, or not readable.
    static func read(_ recording: URL) -> ClipMarkerFile? {
        guard let d = try? Data(contentsOf: url(for: recording)) else { return nil }
        return try? JSONDecoder().decode(ClipMarkerFile.self, from: d)
    }

    /// The markers as they are now in the window: counts what changed, remembers what is gone. false = nothing changed.
    @discardableResult mutating func update(to new: [ClipMarker]) -> Bool {
        let before = self
        let old = Dictionary(markers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let now = Set(new.map(\.id))
        deleted = Self.ids((deleted ?? []).filter { !now.contains($0) } + markers.map(\.id).filter { !now.contains($0) })
        markers = Self.sorted(new.map { m in
            guard let o = old[m.id] else { return m }
            var c = m; c.rev = o.rev
            if c != o { c.rev = (o.rev ?? 0) + 1 }
            return c
        })
        return self != before
    }

    func merged(with other: ClipMarkerFile) -> ClipMarkerFile {
        let gone = Self.ids((deleted ?? []) + (other.deleted ?? []))
        var all: [UUID: ClipMarker] = [:]
        for m in markers + other.markers where !(gone ?? []).contains(m.id) {
            guard let o = all[m.id] else { all[m.id] = m; continue }
            let (a, b) = (m.rev ?? 0, o.rev ?? 0)
            if a > b || (a == b && "\(m)" > "\(o)") { all[m.id] = m }     // a tie: the same choice on both Macs
        }
        return ClipMarkerFile(markers: Self.sorted(Array(all.values)), deleted: gone)
    }

    /// Merges into the file. `file` = what it holds now (nil = could not write: read-only volume, folder gone).
    static func store(_ mine: ClipMarkerFile, for recording: URL) -> (merged: ClipMarkerFile, saved: Bool) {
        let disk = read(recording)
        let m = (disk ?? ClipMarkerFile()).merged(with: mine)
        if m == disk || (disk == nil && m == ClipMarkerFile()) { return (m, true) }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let d = try? enc.encode(m) else { return (m, false) }
        return (m, (try? d.write(to: url(for: recording), options: .atomic)) != nil)
    }

    private static func sorted(_ m: [ClipMarker]) -> [ClipMarker] {
        m.sorted { ($0.time, $0.id.uuidString) < ($1.time, $1.id.uuidString) }
    }
    private static func ids(_ i: [UUID]) -> [UUID]? {
        i.isEmpty ? nil : Set(i).sorted { $0.uuidString < $1.uuidString }
    }
}

/// An item for the Video Cue of the Mac that records, left in the "Clips" folder next to the recording: that Mac takes
/// it in (when it is allowed to) and removes the file. File names only: a clip is always one in that same folder.
struct ClipItemFile: Codable, Equatable {
    struct Clip: Codable, Equatable { var file: String; var name: String; var note: String }
    var item: String
    var startOnAir: Bool
    var clips: [Clip]

    static let ext = "hongmixitem", failedExt = "failed"

    /// nil = not an item file, or it names something outside the folder.
    static func read(_ d: Data) -> ClipItemFile? {
        guard d.count < 1_000_000, var f = try? JSONDecoder().decode(ClipItemFile.self, from: d),
              !f.item.isEmpty, (1...500).contains(f.clips.count),
              f.clips.allSatisfy({ c in !c.file.hasPrefix(".") && !c.file.contains("/")
                  && ["mov", "mp4"].contains((c.file as NSString).pathExtension.lowercased()) }) else { return nil }
        f.item = String(f.item.prefix(200))
        return f
    }
}

enum ClipMath {
    /// The part of the file a marker exports: a clip exactly, a moment from `pre` before to `post` after;
    /// clamped to the file. nil = nothing left (marker outside the file).
    static func range(_ m: ClipMarker, pre: Double, post: Double, duration: Double) -> ClosedRange<Double>? {
        let a = m.isRange ? m.time : m.time - pre
        let b = m.isRange ? (m.end ?? m.time) : m.time + post
        let lo = max(0, a), hi = min(duration, b)
        return hi - lo >= 0.04 ? lo...hi : nil
    }

    /// The parts "play all" goes through, in time order; markers without their end yet or outside the file are left out.
    static func sequence(_ ms: [ClipMarker], pre: Double, post: Double, duration: Double) -> [(id: UUID, range: ClosedRange<Double>)] {
        ms.filter { !$0.isOpen }.sorted { $0.time < $1.time }
            .compactMap { m in range(m, pre: pre, post: post, duration: duration).map { (m.id, $0) } }
    }

    /// A growing recording: its last fragment is still being written, so an export waits until the clip's end
    /// is `margin` seconds behind the live end.
    static let liveMargin = 2.5
    static func ready(end: Double, duration: Double, growing: Bool) -> Bool { !growing || end <= duration - liveMargin }

    /// "1:02:03" / "2:03" (no fraction) for lists and file names.
    static func clock(_ s: Double, separator: String = ":") -> String {
        let t = max(0, Int(s.rounded(.down)))
        let h = t / 3600, m = t / 60 % 60, sec = t % 60
        return h > 0 ? String(format: "%d\(separator)%02d\(separator)%02d", h, m, sec)
                     : String(format: "%d\(separator)%02d", m, sec)
    }

    /// "HongMix_20261219_140000_Highlight_0-12-34_goal by 7.mov": recording name, category, time, note.
    static func fileName(recording: String, category: String, time: Double, note: String, ext: String) -> String {
        var parts = [recording, category, clock(time, separator: "-")]
        let n = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !n.isEmpty { parts.append(String(n.prefix(40))) }
        let bad = CharacterSet(charactersIn: "/\\:?*\"<>|\n\r\t")
        let name = parts.map { $0.components(separatedBy: bad).joined(separator: " ") }.joined(separator: "_")
        return name + "." + ext
    }

    /// Where a 9:16 frame starts (pixels from the left) in a `width` × `height` picture; `x` 0 = left, 1 = right.
    static func verticalCrop(width: Double, height: Double, x: Double) -> (origin: Double, width: Double) {
        let w = min(width, (height * 9 / 16 / 2).rounded() * 2)
        return (((width - w) * min(1, max(0, x))).rounded(), w)
    }
}

/// The categories (keys 1–9). Names can be changed; an empty saved name means the default.
enum ClipCategories {
    static let key = "clipStudioCategories"     // nine lines
    static let count = 9
    /// Categories whose key marks a begin and an end ("2,3" = the third and fourth); the others mark a moment.
    static let rangeKey = "clipStudioRangeCategories"

    static func ranges(saved raw: String) -> Set<Int> {
        Set(raw.split(separator: ",").compactMap { Int($0) }.filter { (0..<count).contains($0) })
    }
    static func togglingRange(_ i: Int, saved raw: String) -> String {
        ranges(saved: raw).symmetricDifference([i]).sorted().map(String.init).joined(separator: ",")
    }

    static func names(saved raw: String, defaults: [String]) -> [String] {
        let lines = raw.components(separatedBy: "\n")
        return (0..<count).map { i in
            let s = i < lines.count ? lines[i].trimmingCharacters(in: .whitespaces) : ""
            return s.isEmpty ? defaults[i] : s
        }
    }

    static func renamed(_ i: Int, to name: String, saved raw: String) -> String {
        var lines = raw.components(separatedBy: "\n")
        while lines.count < count { lines.append("") }
        if (0..<count).contains(i) { lines[i] = name.replacingOccurrences(of: "\n", with: " ") }
        return lines.prefix(count).joined(separator: "\n")
    }

    /// API Value: "1"…"9" or a category name (any case). nil = unknown.
    static func index(of value: String, names: [String]) -> Int? {
        let v = value.trimmingCharacters(in: .whitespaces)
        if let n = Int(v) { return (1...count).contains(n) ? n - 1 : nil }
        return names.firstIndex { $0.compare(v, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }
}

// MARK: - Markers for editors

/// Writes the markers of one recording as a timeline for an editor: FCPXML (Final Cut Pro) and
/// Final Cut Pro 7 XML (xmeml: Premiere Pro, DaVinci Resolve). One clip = the whole recording; every marker is a
/// marker on it at its frame (a clip marker with its length).
enum EditMarkers {
    struct Media {
        var url: URL
        var duration: Double
        var fps: Double
        var width: Int
        var height: Int
    }

    /// Frame duration as a fraction: 29.97 → 1001/30000, 25 → 1/25.
    static func frameDuration(fps: Double) -> (num: Int, den: Int) {
        for (nominal, den) in [(23.976, 24000), (29.97, 30000), (59.94, 60000), (119.88, 120000)] where abs(fps - nominal) < 0.01 {
            return (1001, den)
        }
        return (1, max(1, Int(fps.rounded())))
    }

    /// Timebase and NTSC flag for xmeml: 29.97 → (30, true).
    static func timebase(fps: Double) -> (base: Int, ntsc: Bool) {
        let f = frameDuration(fps: fps)
        return f.num == 1001 ? (f.den / 1000, true) : (f.den, false)
    }

    static func frames(_ seconds: Double, fps: Double) -> Int {
        let f = frameDuration(fps: fps)
        return Int((seconds * Double(f.den) / Double(f.num)).rounded())
    }

    private static func rational(_ frames: Int, fps: Double) -> String {
        let f = frameDuration(fps: fps)
        return frames == 0 ? "0s" : "\(frames * f.num)/\(f.den)s"
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func label(_ m: ClipMarker, _ names: [String]) -> String {
        let cat = (0..<names.count).contains(m.category) ? names[m.category] : "\(m.category + 1)"
        return m.note.isEmpty ? cat : "\(cat): \(m.note)"
    }

    static func fcpxml(_ media: Media, markers: [ClipMarker], names: [String]) -> String {
        let name = escape(media.url.deletingPathExtension().lastPathComponent)
        let total = max(1, frames(media.duration, fps: media.fps))
        let fd = frameDuration(fps: media.fps)
        var x = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE fcpxml>
        <fcpxml version="1.10">
          <resources>
            <format id="r1" frameDuration="\(fd.num)/\(fd.den)s" width="\(media.width)" height="\(media.height)"/>
            <asset id="r2" name="\(name)" start="0s" duration="\(rational(total, fps: media.fps))" hasVideo="1" hasAudio="1" format="r1">
              <media-rep kind="original-media" src="\(escape(media.url.absoluteString))"/>
            </asset>
          </resources>
          <library>
            <event name="HongMix">
              <project name="\(name)">
                <sequence format="r1" duration="\(rational(total, fps: media.fps))" tcStart="0s" tcFormat="NDF">
                  <spine>
                    <asset-clip ref="r2" name="\(name)" offset="0s" start="0s" duration="\(rational(total, fps: media.fps))" format="r1">

        """
        for m in markers.sorted(by: { $0.time < $1.time }) {
            let s = min(frames(m.time, fps: media.fps), total - 1)
            let len = m.isRange ? max(1, min(frames(m.end ?? m.time, fps: media.fps), total) - s) : 1
            x += "              <marker start=\"\(rational(s, fps: media.fps))\" duration=\"\(rational(len, fps: media.fps))\" value=\"\(escape(label(m, names)))\"/>\n"
        }
        x += """
                    </asset-clip>
                  </spine>
                </sequence>
              </project>
            </event>
          </library>
        </fcpxml>

        """
        return x
    }

    static func xmeml(_ media: Media, markers: [ClipMarker], names: [String]) -> String {
        let name = escape(media.url.deletingPathExtension().lastPathComponent)
        let total = max(1, frames(media.duration, fps: media.fps))
        let tb = timebase(fps: media.fps)
        let rate = "<rate><timebase>\(tb.base)</timebase><ntsc>\(tb.ntsc ? "TRUE" : "FALSE")</ntsc></rate>"
        // file://localhost/… : the form Premiere writes itself
        let path = escape("file://localhost" + (media.url.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? media.url.path))
        var x = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE xmeml>
        <xmeml version="4">
          <sequence id="sequence-1">
            <name>\(name)</name>
            <duration>\(total)</duration>
            \(rate)
            <media>
              <video>
                <format><samplecharacteristics>\(rate)<width>\(media.width)</width><height>\(media.height)</height></samplecharacteristics></format>
                <track>
                  <clipitem id="clipitem-1">
                    <name>\(name)</name><duration>\(total)</duration>\(rate)<start>0</start><end>\(total)</end><in>0</in><out>\(total)</out>
                    <file id="file-1">
                      <name>\(escape(media.url.lastPathComponent))</name><pathurl>\(path)</pathurl>\(rate)<duration>\(total)</duration>
                      <media><video><samplecharacteristics><width>\(media.width)</width><height>\(media.height)</height></samplecharacteristics></video><audio><channelcount>2</channelcount></audio></media>
                    </file>
                  </clipitem>
                </track>
              </video>
              <audio>
                <track>
                  <clipitem id="clipitem-2">
                    <name>\(name)</name><duration>\(total)</duration>\(rate)<start>0</start><end>\(total)</end><in>0</in><out>\(total)</out>
                    <file id="file-1"/>
                    <sourcetrack><mediatype>audio</mediatype><trackindex>1</trackindex></sourcetrack>
                  </clipitem>
                </track>
              </audio>
            </media>

        """
        for m in markers.sorted(by: { $0.time < $1.time }) {
            let s = min(frames(m.time, fps: media.fps), total - 1)
            let e = m.isRange ? min(frames(m.end ?? m.time, fps: media.fps), total) : -1
            x += "    <marker><name>\(escape(label(m, names)))</name><comment>\(escape(m.note))</comment><in>\(s)</in><out>\(e)</out></marker>\n"
        }
        x += "  </sequence>\n</xmeml>\n"
        return x
    }
}
