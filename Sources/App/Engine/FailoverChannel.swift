import Foundation

/// HongMix ↔ Output Helper: the shared header (mc_failover.c) in Application Support. HongMix writes a frame
/// number every program frame, whether an output runs, planned pauses and a goodbye before a deliberate quit.
enum FailoverChannel {
    static let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("HongMix/failover.shm")
    static let header: OpaquePointer? = {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return mc_failover_open(url.path)
    }()
    /// The executable's Mach-O UUID: the helper (Backstage) is a byte copy of HongMix, so one build = one id.
    static let build: String = {
        var u = [CChar](repeating: 0, count: 37)
        mc_failover_self_uuid(&u)
        return String(cString: u)
    }()
    static func now() -> Double { Double(mc_failover_now_ns()) / 1e9 }

    // HongMix side
    static func hello() { mc_failover_hello(header, getpid(), build) }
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
        guard s.magic == MC_FAILOVER_MAGIC, s.pid > 0 else { return }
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
            case .takeover(let c): AppLog.warn("Output Helper SHADOW: would take over now (\(c))")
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
