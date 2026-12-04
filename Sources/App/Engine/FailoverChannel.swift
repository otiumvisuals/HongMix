import AppKit
import CoreVideo

/// HongMix ↔ Output Helper: the shared header (mc_failover.c) in Application Support. HongMix writes a frame
/// number every program frame, whether an output runs, planned pauses and a goodbye before a deliberate quit.
enum FailoverChannel {
    /// Application Support/HongMix (crash-resume.json lives here).
    static let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("HongMix/failover.shm")
    /// Shared memory name (shm_open), not a file: nothing of it is written to the disk.
    static let name = "/hongmix-failover"
    static let header: OpaquePointer? = {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        removeOldFiles()
        return mc_failover_open(name)
    }()

    /// Before 4-12-2026 header and monitor frames were files here (up to 33 MB per monitor): remove them once.
    private static func removeOldFiles() {
        let dir = url.deletingLastPathComponent(), fm = FileManager.default
        try? fm.removeItem(at: url)
        for f in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasPrefix("underlay-") && f.hasSuffix(".frame") {
            try? fm.removeItem(at: dir.appendingPathComponent(f))
        }
    }
    /// The executable's Mach-O UUID: the helper (Backstage) is a byte copy of HongMix, so one build = one id.
    static let build: String = {
        var u = [CChar](repeating: 0, count: 37)
        mc_failover_self_uuid(&u)
        return String(cString: u)
    }()
    static func now() -> Double { Double(mc_failover_now_ns()) / 1e9 }

    /// The HongMix before this one went away without signing off (crash, kill, Force Quit). Set by hello().
    private(set) static var previousRunCrashed = false

    /// When this Mac started (seconds since 1970): crash data from before a reboot is stale.
    static func bootTime() -> Double {
        var tv = timeval(), size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &tv, &size, nil, 0) == 0 else { return 0 }
        return Double(tv.tv_sec) + Double(tv.tv_usec) / 1e6
    }

    // HongMix side
    static func hello() {
        var s = mc_failover_snapshot()
        mc_failover_read(header, &s)
        previousRunCrashed = s.magic == MC_FAILOVER_MAGIC && s.pid > 0 && s.pid != getpid() && s.goodbye == 0
            && kill(s.pid, 0) != 0 && errno == ESRCH
            && CrashCheck.isFresh(lastAlive: CrashResume.lastAlive, now: Date().timeIntervalSince1970, bootTime: bootTime())
        mc_failover_hello(header, getpid(), build)
        if previousRunCrashed { AppLog.warn("The previous HongMix ended without quitting (crash): quick start") }
    }
    /// Render thread, after each program frame.
    static func frame(_ seq: UInt64) { mc_failover_frame(header, seq) }
    static func outputs(_ running: Bool) { mc_failover_outputs(header, running ? 1 : 0) }
    /// Before something that stops the render loop on purpose (project load): no alarm while it lasts.
    static func pause(seconds: Double) { mc_failover_pause(header, mc_failover_now_ns() + UInt64(seconds * 1e9)) }
    /// The pause is over now: a stall counts from here.
    static func endPause() { mc_failover_pause(header, mc_failover_now_ns()) }
    static func goodbye() { mc_failover_goodbye(header) }
}

/// Helper side (Backstage), step A of the plan: SHADOW MODE. It applies FailoverRules to what HongMix writes
/// and only logs what it would do ("would take over: process gone"); it changes nothing on air.
final class FailoverWatch {
    private var rules = FailoverRules()
    private var timer: Timer?
    /// The HongMix Backstage watches (from backstage-main.json). A header left by an older, dead run is ignored.
    var watchedPID: Int32 = 0
    /// Called on a takeover (process gone / frames stopped): the monitor underlays show the newest frame at once.
    var onTakeover: (() -> Void)?
    private var warnedVersion = false, warnedBuild = false

    func start() {
        let t = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in self?.poll() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        AppLog.info("Output Helper: shadow mode (logs what it would do, changes nothing)")
    }

    private func poll() {
        var s = mc_failover_snapshot()
        mc_failover_read(FailoverChannel.header, &s)
        guard s.magic == MC_FAILOVER_MAGIC, s.pid > 0, s.pid == watchedPID else { return }
        guard s.version == MC_FAILOVER_VERSION else {
            if !warnedVersion { warnedVersion = true; AppLog.error("Output Helper: HongMix speaks protocol \(s.version), helper \(MC_FAILOVER_VERSION): not watching") }
            return
        }
        let theirBuild = withUnsafeBytes(of: s.build) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
        if theirBuild != FailoverChannel.build && !warnedBuild {
            warnedBuild = true
            AppLog.warn("Output Helper: HongMix build \(theirBuild), helper build \(FailoverChannel.build)")
        }
        let now = FailoverChannel.now()
        let alive = kill(s.pid, 0) == 0 || errno == EPERM
        let o = FailoverObservation(now: now, processAlive: alive, goodbye: s.goodbye != 0, frameSeq: s.frame_seq,
                                    outputsRunning: s.outputs_running != 0,
                                    pauseUntil: s.pause_until_ns == 0 ? 0 : Double(s.pause_until_ns) / 1e9)
        let before = rules.state
        for e in rules.step(o) {
            switch e {
            case .takeover(let c):
                onTakeover?()
                AppLog.warn("Output Helper SHADOW: would take over now (\(c))")
            case .warning(let c): AppLog.info("Output Helper: holding the last frame (\(c))")
            case .returned: AppLog.info("Output Helper SHADOW: would switch back to the program")
            }
        }
        // shadow: nothing was taken over, so once HongMix renders again act as if the operator switched back
        if rules.state == .fallback, alive, now - Double(s.frame_ns) / 1e9 < 0.1, rules.returnToProgram(now: now) {
            AppLog.info("Output Helper SHADOW: HongMix renders again; watching again")
        }
        if rules.state != before, rules.state == .armed || rules.state == .disarmed, before != .holding, before != .pause {
            AppLog.info("Output Helper: \(rules.state == .armed ? "armed" : "disarmed")")
        }
    }
}

/// The picture of each monitor output, shared with the helper so it can keep showing it if HongMix goes
/// away (an "underlay" window just below HongMix's own). One shared memory region per monitor.
enum UnderlayFrames {
    /// Shared memory name per monitor (macOS allows 31 characters): a stable FNV-1a hash of the screen key.
    static func name(forScreen key: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in key.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return "/hongmix-ul-" + String(h, radix: 16)
    }
}

/// HongMix side: copies each monitor output's newest frame into its shared file, 5 times a second, on its own
/// queue (never the render thread). Main thread calls `setTargets` when monitor outputs change.
final class UnderlayFeed {
    static let shared = UnderlayFeed()
    private let queue = DispatchQueue(label: "HongMix.underlay", qos: .utility)
    private var groups: [String: [String: VideoSlot]] = [:] // queue only: "map" (DisplayMap), "fullscreen"
    private var targets: [String: VideoSlot] = [:]          // queue only: all groups together
    private var files: [String: OpaquePointer] = [:]        // queue only
    private var copied: [String: (UInt64, UnsafeMutableRawPointer)] = [:]   // queue only: last frame copied per monitor
    private var timer: DispatchSourceTimer?

    func setTargets(_ group: String, _ g: [String: VideoSlot]) {
        queue.async { [self] in
            groups[group] = g
            let t = groups.values.reduce(into: [String: VideoSlot]()) { $0.merge($1) { a, _ in a } }
            for (k, f) in files where t[k] == nil { mc_shared_frame_close(f); files[k] = nil; copied[k] = nil }
            targets = t
            if t.isEmpty { timer?.cancel(); timer = nil }       // no monitor output left: stop waking up
            if timer == nil && !t.isEmpty {
                let s = DispatchSource.makeTimerSource(queue: queue)
                s.schedule(deadline: .now(), repeating: 0.2)
                s.setEventHandler { [weak self] in self?.copyFrames() }
                s.resume()
                timer = s
            }
        }
    }

    private func copyFrames() {
        for (key, slot) in targets {
            let n = slot.frameCount                               // before latest(): a frame in between is copied again next time
            guard let pb = slot.latest(), CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_32BGRA else { continue }
            // unchanged picture (a still, a paused clip): no 8–33 MB copy. The buffer is part of the key because a
            // substitute frame replaces it without counting a frame.
            let id = Unmanaged.passUnretained(pb).toOpaque()
            if let c = copied[key], c.0 == n, c.1 == id { continue }
            if files[key] == nil { files[key] = mc_shared_frame_open(UnderlayFrames.name(forScreen: key)) }
            guard let f = files[key] else { continue }
            CVPixelBufferLockBaseAddress(pb, .readOnly)
            if let base = CVPixelBufferGetBaseAddress(pb) {
                _ = mc_shared_frame_write(f, base, UInt32(CVPixelBufferGetWidth(pb)), UInt32(CVPixelBufferGetHeight(pb)),
                                          UInt32(CVPixelBufferGetBytesPerRow(pb)))
                copied[key] = (n, id)
            }
            CVPixelBufferUnlockBaseAddress(pb, .readOnly)
        }
    }
}

/// Helper side: one borderless window per monitor output, just below HongMix's own (screenSaver − 1), showing
/// that monitor's last shared frame. Hidden under HongMix normally; when HongMix's window goes away (crash),
/// the picture is already there: the stage screen never shows the desktop.
final class UnderlayWindows {
    private var windows: [String: (window: NSWindow, file: OpaquePointer, seq: UInt32)] = [:]
    private lazy var buffer = [UInt8](repeating: 0, count: 3840 * 2160 * 4)   // MC_SHARED_FRAME_MAX_BYTES; only once a monitor has an output

    /// Main thread: the monitors HongMix says have an output (from backstage-main.json).
    func reconcile(_ keys: [String]) {
        let wanted = Set(keys)
        for (k, w) in windows where !wanted.contains(k) || MonitorIdentity.screen(forKey: k) == nil {
            w.window.orderOut(nil); w.window.close(); mc_shared_frame_close(w.file); windows[k] = nil
        }
        for k in wanted where windows[k] == nil {
            guard let s = MonitorIdentity.screen(forKey: k), let f = mc_shared_frame_open(UnderlayFrames.name(forScreen: k)) else { continue }
            let w = NSWindow(contentRect: s.frame, styleMask: [.borderless], backing: .buffered, defer: false, screen: s)
            w.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)   // just below HongMix's monitor window
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            w.isOpaque = true
            w.backgroundColor = .black
            w.hasShadow = false
            w.ignoresMouseEvents = true
            w.isReleasedWhenClosed = false
            let v = NSView(frame: NSRect(origin: .zero, size: s.frame.size))
            v.wantsLayer = true
            v.layer?.backgroundColor = NSColor.black.cgColor
            v.layer?.contentsGravity = .resizeAspect
            w.contentView = v
            w.setFrame(s.frame, display: true)
            w.orderFrontRegardless()
            windows[k] = (w, f, 0)
        }
        for (k, w) in windows { if let s = MonitorIdentity.screen(forKey: k), w.window.frame != s.frame { w.window.setFrame(s.frame, display: true) } }
        refresh()
    }

    /// Main thread: show each monitor's newest shared frame (twice a second, and at once when HongMix goes away).
    func refresh() {
        for (k, w) in windows {
            var width: UInt32 = 0, height: UInt32 = 0, stride: UInt32 = 0, seq: UInt32 = 0
            let got = buffer.withUnsafeMutableBytes {
                mc_shared_frame_read(w.file, $0.baseAddress, $0.count, &width, &height, &stride, &seq)
            }
            guard got == 1, seq != w.seq, width > 0, height > 0 else { continue }
            let data = Data(buffer.prefix(Int(height * stride)))
            guard let provider = CGDataProvider(data: data as CFData),
                  let img = CGImage(width: Int(width), height: Int(height), bitsPerComponent: 8, bitsPerPixel: 32,
                                    bytesPerRow: Int(stride), space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                                    provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { continue }
            w.window.contentView?.layer?.contents = img
            windows[k]?.seq = seq
        }
    }
}
