import Foundation

/// What the Output Helper sees of HongMix at one moment (read from the shared header).
struct FailoverObservation {
    var now: Double                 // seconds, monotonic clock
    var processAlive: Bool
    var goodbye: Bool               // HongMix signed off before quitting
    var frameSeq: UInt64            // counts up with every rendered program frame
    var outputsRunning: Bool
    var pauseUntil: Double          // a planned pause (project load, format change) lasts until then; 0 = none
}

enum FailoverEvent: Equatable {
    enum Cause: Equatable { case processGone, framesStopped, manual }
    case takeover(Cause)
    case warning(Cause)             // not a takeover: for the log and the operator
    case returned                   // back on the program
}

/// When the helper takes over HongMix's program output, and when it must not. Pure: no app types, no clock
/// of its own (tests/failover). The rules are in the doc "HongMix Failover-architectuur v2":
///  - a process that is gone without signing off takes over whenever an output runs (a hard fact)
///  - a stall takes over only when armed (an output running + 10 s of steady frames), after 2 s
///  - a planned pause never takes over while it lasts; a stall is counted from its end
///  - back to the program by hand, or (when set) after 3 s of steady frames — never automatically again
///    after a second takeover within 60 s of a return
struct FailoverRules {
    struct Settings {
        var armAfter = 10.0         // steady frames needed (with an output running) before a stall may act
        var holdAfter = 0.3         // no new frame for this long = hold the last frame (and "steady" is broken)
        var hangAfter = 2.0         // no new frame for this long while the process lives = take over
        var autoReturn = false
        var returnAfter = 3.0       // steady frames before an automatic return
        var pingPongWindow = 60.0   // a takeover this soon after a return blocks the automatic return
    }
    enum State: Equatable { case disarmed, armed, holding, pause, fallback }
    var settings = Settings()
    private(set) var state: State = .disarmed

    private var lastSeq: UInt64?
    private var lastAdvance = 0.0       // when frameSeq last changed
    private var steadySince: Double?    // frames have kept coming since then
    private var lastOutputs = false
    private var lastReturn: Double?
    private var autoReturnBlocked = false

    mutating func step(_ o: FailoverObservation) -> [FailoverEvent] {
        if o.frameSeq != lastSeq {
            lastSeq = o.frameSeq
            if steadySince == nil || o.now - lastAdvance > settings.holdAfter { steadySince = o.now }
            lastAdvance = o.now
        } else if o.now - lastAdvance > settings.holdAfter {
            steadySince = nil
        }
        lastOutputs = o.outputsRunning
        if state == .fallback {
            if settings.autoReturn, !autoReturnBlocked, o.processAlive, steady(o.now) >= settings.returnAfter {
                backToProgram(o.now)
                return [.returned]
            }
            return []
        }
        if o.goodbye || !o.outputsRunning { disarm(); return [] }
        if !o.processAlive { return enterFallback(.processGone, o.now) }
        if state == .disarmed {
            if steady(o.now) >= settings.armAfter { state = .armed }
            return []
        }
        if o.pauseUntil > o.now { state = .pause; return [] }
        // a pause that just ended: the stall is counted from its end, not from the last frame before it
        if state == .pause { lastAdvance = max(lastAdvance, o.pauseUntil); state = .armed }
        let stalled = o.now - lastAdvance
        if stalled >= settings.hangAfter { return enterFallback(.framesStopped, o.now) }
        if stalled > settings.holdAfter {
            if state == .armed { state = .holding; return [.warning(.framesStopped)] }
        } else {
            state = .armed
        }
        return []
    }

    /// Panic button / Stream Deck: to the backup now (an output must be running).
    mutating func takeOver(now: Double) -> [FailoverEvent] {
        guard lastOutputs, state != .fallback else { return [] }
        return enterFallback(.manual, now)
    }

    /// The operator switches back. Refused while no frames come.
    mutating func returnToProgram(now: Double) -> Bool {
        guard state == .fallback, now - lastAdvance <= settings.holdAfter else { return false }
        backToProgram(now)
        autoReturnBlocked = false
        return true
    }

    private func steady(_ now: Double) -> Double { steadySince.map { now - $0 } ?? 0 }

    private mutating func enterFallback(_ cause: FailoverEvent.Cause, _ now: Double) -> [FailoverEvent] {
        if let r = lastReturn, now - r < settings.pingPongWindow { autoReturnBlocked = true }
        state = .fallback
        return [.takeover(cause)]
    }

    private mutating func backToProgram(_ now: Double) {
        lastReturn = now
        disarm()
    }

    private mutating func disarm() {
        state = .disarmed
        steadySince = nil
    }
}

/// Pure checks for picking up after a crash (CrashResume), here so tests/failover runs them without the app.
enum CrashCheck {
    static let freshFor = 300.0     // crash data older than 5 min (power cut, panic, days later) is not resumed

    /// Resume only after a crash that just happened, on this boot. Times: wall clock, seconds since 1970.
    static func isFresh(lastAlive: Double?, now: Double, bootTime: Double) -> Bool {
        guard let t = lastAlive else { return false }
        return t > bootTime && now - t >= 0 && now - t < freshFor
    }

    /// A resumed run that crashed again within 2 min is not resumed again (the media itself may crash it).
    static func isCrashLoop(resumedAt: Double?, lastAlive: Double?) -> Bool {
        guard let r = resumedAt, let a = lastAlive else { return false }
        return a - r < 120
    }
}
