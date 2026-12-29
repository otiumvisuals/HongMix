import Foundation
import AVFoundation

/// The presenter's fragments: made from files, Clip Studio clips or the running recording, kept in one folder, given to
/// TelePlayer (Program) and to the presenter's page.
@MainActor final class Telestrator: ObservableObject {
    static let shared = Telestrator()
    static let aiKey = "telestratorAI"
    /// Movies/HongMix/Telestrator, one folder per fragment and the list.
    nonisolated static let folder = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("HongMix/Telestrator")
    nonisolated static func files(_ id: UUID) -> TeleFiles { TeleFiles(dir: folder.appendingPathComponent(id.uuidString)) }
    private static var list: URL { folder.appendingPathComponent("fragments.json") }

    @Published private(set) var fragments: [TeleFragment] = [] { didSet { if loaded, fragments != oldValue { listed = false; save(); tell() } } }
    @Published private(set) var progress: [UUID: Double] = [:]       // AI frames being made
    @Published private(set) var connected = false
    @Published var locked = false { didSet { TelePlayer.shared.set(locked: locked); tell() } }
    @Published private(set) var message = ""
    @Published private(set) var size = ""                             // of all fragments on disk

    weak var engine: SwitcherEngine?
    private var loaded = false, timer: Timer?
    private var socket: TeleSocket?
    private var lastStatus = "", listed = false
    private var live: Set<UUID> = []                                 // cut from a recording that still runs
    private var making = false, smoothing = false
    private var model: AIInterpolator?
    private let io = DispatchQueue(label: "hongmix.telestrator.io", qos: .utility)

    func attach(_ e: SwitcherEngine) { engine = e; begin() }

    /// First use: reads the list and opens what is ready.
    func begin() {
        if let e = engine { TelePlayer.shared.set(format: e.format) }
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in MainActor.assumeIsolated { Telestrator.shared.beat() } }
        let u = Self.list
        io.async {
            var l: [TeleFragment] = []
            if let d = try? Data(contentsOf: u) {
                do { l = try JSONDecoder().decode([TeleFragment].self, from: d) } catch {      // keep what we can't read
                    AppLog.error("Telestrator list unreadable, kept as fragments-old.json: \(error.localizedDescription)")
                    try? d.write(to: Self.folder.appendingPathComponent("fragments-old.json"))
                }
            }
            DispatchQueue.main.async { [l] in MainActor.assumeIsolated {
                self.loaded = true; self.listed = false
                self.fragments = l + self.fragments
                for f in l where f.ready { self.open(f) }
                self.save()
                self.next()
            } }
        }
    }

    private func save() {
        let l = fragments, u = Self.list
        io.async {
            do {
                try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
                try JSONEncoder().encode(l).write(to: u, options: .atomic)
            } catch { AppLog.error("Telestrator list: \(error.localizedDescription)") }
            let all = FileManager.default.enumerator(at: Self.folder, includingPropertiesForKeys: [.fileSizeKey])?.compactMap { ($0 as? URL).flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize } }
            let t = ByteCountFormatter.string(fromByteCount: Int64(all?.reduce(0, +) ?? 0), countStyle: .file)
            DispatchQueue.main.async { MainActor.assumeIsolated { if self.size != t { self.size = t } } }
        }
    }

    private func change(_ id: UUID, _ f: (inout TeleFragment) -> Void) { if let i = fragments.firstIndex(where: { $0.id == id }) { f(&fragments[i]) } }

    // MARK: fragments

    func add(_ file: URL, from: Double = 0, to: Double? = nil, name: String, growing: Bool = false) {
        begin()
        let f = TeleFragment(name: String(name.prefix(80)), source: file.path, start: from, end: to)
        if growing { live.insert(f.id) }
        fragments.append(f); next()
    }

    /// "Save moment": the last seconds of the running recording, and a little of what follows.
    @discardableResult func moment(_ seconds: Double, name: String = "") -> String? {
        guard let rec = ClipStudio.runningRecordings(engine).first else { message = L("녹화가 실행 중이 아닙니다"); return "No recording running" }
        message = ""
        let now = Date().timeIntervalSince(rec.output.fileStartedAt), r = TeleMath.moment(now: now, back: seconds, after: 3)
        let f = TeleFragment(name: name.isEmpty ? ClipMath.clock(now) : String(name.prefix(80)), source: rec.url.path, start: r.lowerBound, end: r.upperBound)
        live.insert(f.id); fragments.append(f); next()
        AppLog.info("Telestrator moment at \(ClipMath.clock(now)) in \(rec.url.lastPathComponent)")
        return nil
    }

    func remove(_ id: UUID) {
        guard fragments.contains(where: { $0.id == id }) else { return }
        fragments.removeAll { $0.id == id }; progress[id] = nil; live.remove(id)
        TelePlayer.shared.set(id, nil)
        let d = Self.files(id).dir
        io.asyncAfter(deadline: .now() + 1) { try? FileManager.default.removeItem(at: d) }     // our own copies, never the source
    }
    func removeAll() { for f in fragments { remove(f.id) } }
    func rename(_ id: UUID, _ n: String) { let n = n.trimmingCharacters(in: .whitespacesAndNewlines); if !n.isEmpty { change(id) { $0.name = String(n.prefix(80)) } } }
    func retry(_ id: UUID) { change(id) { $0.error = nil }; next() }
    func order(_ ids: [UUID]) {
        let known = ids.filter { id in fragments.contains { $0.id == id } }
        let rank = Dictionary(known.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        fragments = fragments.enumerated().sorted { (rank[$0.element.id] ?? Int.max, $0.offset) < (rank[$1.element.id] ?? Int.max, $1.offset) }.map(\.element)
    }
    func aiChanged() { next() }
    func clearInk() { TelePlayer.shared.clearInk(); socket?.send(#"{"op":"clear"}"#) }

    private func open(_ f: TeleFragment) {
        let files = Self.files(f.id)
        Task.detached(priority: .userInitiated) {
            do {
                let w = try await TeleReader.open(files.work), a = try? Data(contentsOf: files.audio, options: .alwaysMapped)
                let s = f.smooth ? try? await TeleReader.open(files.smooth) : nil
                TelePlayer.shared.set(f.id, .init(work: w, smooth: s, audio: a, fps: f.fps, end: f.last))
            } catch { await MainActor.run { self.change(f.id) { $0.ready = false; $0.smooth = false }; self.next() } }      // files gone: make them again
        }
    }

    /// One fragment at a time, then the AI frames of what is ready.
    private func next() {
        guard loaded, !making, let f = fragments.first(where: { !$0.ready && $0.error == nil }) else { smoothNext(); return }
        making = true
        let fmt = engine?.format ?? .defaultFormat, files = Self.files(f.id), src = URL(fileURLWithPath: f.source), growing = live.contains(f.id)
        Task.detached(priority: .userInitiated) {
            let r: Result<(duration: Double, fps: Double), Error>
            do {
                if growing, let end = f.end {       // until the recording has written this far
                    for _ in 0..<60 {
                        let d = (try? await AVFragmentedAsset(url: src, options: nil).load(.duration).seconds) ?? 0
                        let runs = await MainActor.run { ClipStudio.runningRecordings(self.engine).contains { $0.url == src } }
                        if ClipMath.ready(end: end, duration: d, growing: runs) { break }
                        try await Task.sleep(nanoseconds: 500_000_000)
                    }
                }
                r = .success(try await TeleMaker.make(src, from: f.start, to: f.end, size: (fmt.width, fmt.height), files: files))
            } catch { r = .failure(error) }
            await MainActor.run {
                self.making = false; self.live.remove(f.id)
                switch r {
                case .success(let v):
                    self.change(f.id) { $0.duration = v.duration; $0.fps = v.fps; $0.ready = true; $0.smooth = false }
                    if let g = self.fragments.first(where: { $0.id == f.id }) { self.open(g) } else { try? FileManager.default.removeItem(at: files.dir) }
                case .failure(let e):
                    self.change(f.id) { $0.error = e.localizedDescription }
                    AppLog.error("Telestrator \(f.name): \(e.localizedDescription)")
                }
                self.next()
            }
        }
    }

    // MARK: AI frames for slow motion

    static var aiOn: Bool { UserDefaults.standard.object(forKey: aiKey) as? Bool ?? true }

    private func smoothNext() {
        guard Self.aiOn, ReplayCaps.aiSupported, !smoothing, let e = engine, let f = fragments.first(where: { $0.ready && !$0.smooth && progress[$0.id] != -1 }) else { return }
        smoothing = true; progress[f.id] = 0
        let files = Self.files(f.id), had = model
        Task.detached(priority: .utility) {
            var ok = false, stopped = false
            var used = had
            do {
                let size = try await TeleReader.open(files.work)
                if used?.width != size.width || used?.height != size.height { used = AIInterpolator(width: size.width, height: size.height) }
                guard let m = used else { throw TeleError("AI") }
                ok = try await TeleMaker.smooth(files, model: m, wait: {
                    // the program first: give way while it is tight or the telestrator itself is moving
                    while e.programStressed(within: 3) || TelePlayer.shared.busy { try? await Task.sleep(nanoseconds: 100_000_000) }
                    try? await Task.sleep(nanoseconds: 6_000_000)
                    let go = await MainActor.run { Self.aiOn && self.fragments.contains { $0.id == f.id } && self.fragments.allSatisfy { $0.ready || $0.error != nil } }
                    if !go { stopped = true }
                    return go
                }, progress: { p in DispatchQueue.main.async { MainActor.assumeIsolated { self.progress[f.id] = p } } })
                if ok { TelePlayer.shared.set(f.id, smooth: try await TeleReader.open(files.smooth)) }
            } catch { AppLog.warn("Telestrator AI frames \(f.name): \(error.localizedDescription)") }
            let done = ok, again = stopped, keep = used
            await MainActor.run {
                self.model = keep; self.smoothing = false
                self.progress[f.id] = done || again ? nil : -1       // -1: this one can't; frames are blended instead
                if done { self.change(f.id) { $0.smooth = true } }
                self.next()
            }
        }
    }

    // MARK: the presenter's page

    func take(_ s: TeleSocket) {
        begin()
        if let old = socket, old !== s { old.send(#"{"op":"taken"}"#); old.active = false }
        socket = s; connected = true; lastStatus = ""; listed = false
        TelePlayer.shared.now { j in s.send(j); DispatchQueue.main.async { MainActor.assumeIsolated { self.tell() } } }
    }
    func gone(_ s: TeleSocket) { if socket === s { socket = nil; connected = false } }

    func handle(_ m: TeleMessage) {
        guard !locked || ["marks", "moment", "name"].contains(m.op) else { return }
        switch m.op {
        case "moment": moment(m.seconds ?? 10, name: m.name ?? "")
        case "name": if let id = m.id { rename(id, m.name ?? "") }
        case "remove": if let id = m.id { remove(id) }
        case "order": order(m.ids ?? [])
        case "trim":
            guard let id = m.id, let a = m.a, let b = m.b else { return }
            change(id) { $0.trim(a, b) }
            if let f = fragments.first(where: { $0.id == id }) { TelePlayer.shared.set(id, end: f.last) }
        case "marks":
            guard let id = m.id else { return }
            let l = (m.marks ?? []).prefix(TeleFragment.maxMarks).compactMap { k -> TeleMark? in
                let s = TeleStroke.clean(k.strokes); return s.isEmpty || !k.t.isFinite ? nil : TeleMark(t: max(0, k.t), strokes: s)
            }
            change(id) { $0.marks = l }
        default: break
        }
    }

    private func beat() {
        if let e = engine { TelePlayer.shared.set(format: e.format) }
        if socket != nil { tell() }
    }

    private func tell() {
        guard let socket else { return }
        if !listed, loaded {
            listed = true
            socket.send(WebRemote.json(["op": "list", "fragments": fragments.map { f -> [String: Any] in
                var d: [String: Any] = ["id": f.id.uuidString, "name": f.name, "dur": f.duration, "fps": f.fps, "in": f.trimIn, "out": f.last, "ready": f.ready, "smooth": f.smooth,
                                        "marks": f.marks.map { ["t": $0.t, "strokes": $0.strokes.map { ["tool": $0.tool.rawValue, "color": $0.color, "pts": $0.pts] as [String: Any] }] as [String: Any] }]
                if let e = f.error { d["error"] = e }
                return d
            }]))
        }
        let air = engine.map { e in e.inputs.contains { $0.kind == .telestrator && e.isOnAir($0.id) } } ?? false
        let s = WebRemote.json(["op": "status", "onAir": air, "locked": locked, "rec": !ClipStudio.runningRecordings(engine).isEmpty,
                                "labels": ClipStudio.shared.categories.map(\.name),
                                "ai": Dictionary(uniqueKeysWithValues: progress.map { ($0.key.uuidString, ($0.value * 20).rounded() / 20) })] as [String: Any])
        if s != lastStatus { lastStatus = s; socket.send(s) }
    }

    // MARK: API

    func api(_ fn: String, _ value: String, _ e: SwitcherEngine) -> String? {
        attach(e)
        switch fn {
        case "telestratoradd":
            let p = (value as NSString).expandingTildeInPath
            guard FileManager.default.fileExists(atPath: p) else { return "File not found" }
            add(URL(fileURLWithPath: p), name: ((p as NSString).lastPathComponent as NSString).deletingPathExtension)
        case "telestratormoment":
            let v = value.split(separator: ",", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if let s = v.first, Double(s) == nil { return "Value=seconds[,name]" }
            return moment(v.first.flatMap(Double.init) ?? 10, name: v.count > 1 ? v[1] : "")
        case "telestratorclear": clearInk()
        case "telestratorlock":
            switch value.lowercased() { case "on": locked = true; case "off": locked = false; case "", "toggle": locked.toggle(); default: return "Value=on|off|toggle" }
        case "telestratortest":        // test hook
            if value == "reset" { TelePlayer.shared.resetStats(); return nil }
            let p = TelePlayer.shared, (t, s) = p.q.sync { (p.transport, p.stats) }
            return "connected=\(connected) locked=\(locked) playing=\(t.playing) rate=\(t.rate) pos=\(t.panes.map { String(format: "%.4f", $0.pos) }.joined(separator: ",")) frames=\(s.frames) slow=\(s.slow) worst=\(String(format: "%.1f", s.worst)) link=\(TelestratorRemote.link)"
                + fragments.map { "\n\($0.id) \($0.name) \(String(format: "%.2f", $0.duration)) s \($0.fps) fps ready=\($0.ready) smooth=\($0.smooth) marks=\($0.marks.count) \($0.error ?? "")" }.joined()
        default: return "unknown function"
        }
        return nil
    }
}
