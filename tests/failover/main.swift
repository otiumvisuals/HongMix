// Output Helper failover rules (FailoverRules): when the helper takes over, and when it must not.
import Foundation

var failures = 0
func check(_ ok: Bool, _ msg: String) { if !ok { failures += 1; print("FAIL: \(msg)") } }

/// A simulated HongMix seen by the helper: frames at 30 fps while `rendering`, one observation every 20 ms.
struct Sim {
    var rules = FailoverRules()
    var now = 0.0
    var seq: UInt64 = 0
    var rendering = true
    var alive = true
    var goodbye = false
    var outputs = true
    var pauseUntil = 0.0
    var events: [FailoverEvent] = []
    private var nextFrame = 0.0

    mutating func run(_ seconds: Double) {
        let end = now + seconds
        while now < end - 1e-9 {
            now += 0.02
            if rendering && alive && now >= nextFrame { seq += 1; nextFrame = now + 1.0 / 30 }
            let o = FailoverObservation(now: now, processAlive: alive, goodbye: goodbye, frameSeq: seq,
                                        outputsRunning: outputs, pauseUntil: pauseUntil)
            events += rules.step(o)
        }
    }
    var takeovers: [FailoverEvent.Cause] { events.compactMap { if case .takeover(let c) = $0 { return c } else { return nil } } }
}

// 1. Not armed (just started, no output running): a crash does nothing automatically
do {
    var s = Sim(); s.outputs = false
    s.run(20); s.alive = false; s.run(5)
    check(s.takeovers.isEmpty, "no output running: never takes over")
    check(s.rules.state == .disarmed, "stays disarmed")
}

// 2. Armed after 10 s of steady frames with an output running; a crash then takes over at once
do {
    var s = Sim()
    s.run(9.5)
    check(s.rules.state == .disarmed, "not armed before 10 s of steady frames")
    s.run(1)
    check(s.rules.state == .armed, "armed after 10 s of steady frames with an output running")
    s.alive = false; s.run(0.02)
    check(s.takeovers == [.processGone], "process gone without signing off: takes over within one observation")
    check(s.rules.state == .fallback, "in fallback")
}

// 3. Signed off before quitting (normal Quit, SIGTERM from a script): no takeover
do {
    var s = Sim(); s.run(11)
    s.goodbye = true; s.run(0.1); s.alive = false; s.run(5)
    check(s.takeovers.isEmpty, "signed off, then gone: no takeover")
    check(s.rules.state == .disarmed, "signed off: disarmed")
}

// 4. The output stops (show over): disarmed, a crash afterwards does nothing
do {
    var s = Sim(); s.run(11)
    s.outputs = false; s.run(0.1)
    check(s.rules.state == .disarmed, "output stopped: disarmed")
    s.alive = false; s.run(3)
    check(s.takeovers.isEmpty, "crash after the show: no takeover")
}

// 5. A stall under load (1 s): hold the last frame, warn, no takeover; frames back = armed again
do {
    var s = Sim(); s.run(11)
    s.rendering = false; s.run(0.2)
    check(s.rules.state == .armed, "under 300 ms: nothing happens")
    s.run(0.8)
    check(s.rules.state == .holding, "1 s without frames: holding the last frame")
    check(s.events.contains(.warning(.framesStopped)), "a warning for the log")
    s.rendering = true; s.run(0.2)
    check(s.rules.state == .armed && s.takeovers.isEmpty, "frames back: armed again, no takeover")
}

// 6. The render loop hangs while the process lives (kill -STOP): takeover after 2 s
do {
    var s = Sim(); s.run(11)
    s.rendering = false; s.run(1.9)
    check(s.takeovers.isEmpty, "1.9 s: still holding")
    s.run(0.2)
    check(s.takeovers == [.framesStopped], "2 s without frames: takes over (frames stopped)")
}

// 7. A planned pause (project load, format change): no warning, no takeover while it lasts
do {
    var s = Sim(); s.run(11)
    s.pauseUntil = s.now + 5; s.rendering = false; s.run(4.9)
    check(s.takeovers.isEmpty && !s.events.contains(.warning(.framesStopped)), "announced 5 s pause: no warning, no takeover")
    check(s.rules.state == .pause, "in a planned pause")
    s.rendering = true; s.run(0.5)
    check(s.rules.state == .armed && s.takeovers.isEmpty, "frames back after the pause: armed")
}
do {
    var s = Sim(); s.run(11)
    s.pauseUntil = s.now + 3; s.rendering = false; s.run(3 + 1.9)
    check(s.takeovers.isEmpty, "pause over, frames still gone: the 2 s count starts at the pause's end")
    s.run(0.2)
    check(s.takeovers == [.framesStopped], "2 s after the pause: takes over")
}
do {
    var s = Sim(); s.run(11)
    s.pauseUntil = s.now + 10; s.run(1); s.alive = false; s.run(0.02)
    check(s.takeovers == [.processGone], "a crash during a planned pause is still a crash")
}

// 8. A crash before it is armed, with an output running: a process that is gone is a hard fact
do {
    var s = Sim(); s.run(5); s.alive = false; s.run(0.02)
    check(s.takeovers == [.processGone], "crash 5 s after start with an output running: takes over")
}
do {
    var s = Sim(); s.run(5); s.rendering = false; s.run(4)
    check(s.takeovers.isEmpty, "not armed yet: a stall alone never takes over")
}

// 9. Back to the program: by hand by default; automatically only when set, after 3 s of steady frames
do {
    var s = Sim(); s.run(11); s.alive = false; s.run(1)
    s.alive = true; s.run(10)                     // HongMix restarted and renders again
    check(s.rules.state == .fallback, "default: stays on the backup until the operator switches back")
    check(s.rules.returnToProgram(now: s.now), "operator switches back while frames come")
    check(s.rules.state == .disarmed, "back on the program; re-arms after 10 s")
    s.run(11)
    check(s.rules.state == .armed, "re-armed")
}
do {
    var s = Sim(); s.run(11); s.alive = false; s.run(1)
    check(!s.rules.returnToProgram(now: s.now), "no frames: switching back is refused")
}
do {
    var s = Sim(); s.rules.settings.autoReturn = true
    s.run(11); s.alive = false; s.run(1); s.alive = true; s.run(2.9)
    check(s.rules.state == .fallback, "auto return: not before 3 s of steady frames")
    s.run(0.2)
    check(s.events.last == .returned && s.rules.state == .disarmed, "auto return after 3 s of steady frames")
    // ping-pong: wrong again within 60 s of a return = stay on the backup until the operator switches back
    s.run(20); s.alive = false; s.run(1); s.alive = true; s.run(10)
    check(s.rules.state == .fallback, "second takeover within 60 s of a return: no automatic return")
    check(s.rules.returnToProgram(now: s.now), "the operator can still switch back")
}

// 10. Panic button: the operator takes over by hand, in any state with an output running
do {
    var s = Sim(); s.run(3)
    s.events += s.rules.takeOver(now: s.now)
    check(s.takeovers == [.manual] && s.rules.state == .fallback, "manual takeover")
}

// 11. Crash data: only fresh, on this boot; no second resume right after a resume
do {
    let boot = 1_000_000.0, now = boot + 3600
    check(CrashCheck.isFresh(lastAlive: now - 10, now: now, bootTime: boot), "crash 10 s ago: resume")
    check(!CrashCheck.isFresh(lastAlive: now - 400, now: now, bootTime: boot), "crash 400 s ago: stale")
    check(!CrashCheck.isFresh(lastAlive: boot - 5, now: boot + 60, bootTime: boot), "before a reboot (power cut): stale")
    check(!CrashCheck.isFresh(lastAlive: nil, now: now, bootTime: boot), "no heartbeat (older build): no resume")
    check(!CrashCheck.isFresh(lastAlive: now + 50, now: now, bootTime: boot), "clock set back: no resume")
    check(CrashCheck.isCrashLoop(resumedAt: now - 30, lastAlive: now - 20), "crashed 10 s after a resume: loop")
    check(!CrashCheck.isCrashLoop(resumedAt: now - 3000, lastAlive: now - 20), "crashed long after a resume: resume again")
    check(!CrashCheck.isCrashLoop(resumedAt: nil, lastAlive: now - 20), "first crash: no loop")
}

if failures == 0 { print("failover: all checks passed") } else { print("failover: \(failures) failed"); exit(1) }
