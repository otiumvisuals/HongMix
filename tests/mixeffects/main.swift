import Foundation

// Standalone test of one mix/effects bank (MEState): transitions, T-bar, stinger, overlays, FTB, audio weights.
//   bash tests/mixeffects/run.sh

extension KeyedDecodingContainer {   // test shim for the app's decoding helper (InputModel.swift)
    func value<T: Decodable>(_ key: Key, _ fallback: T) -> T { (try? decodeIfPresent(T.self, forKey: key)) ?? fallback }
}

var failures = 0
func check(_ ok: Bool, _ name: String) {
    print(ok ? "ok   \(name)" : "FAIL \(name)")
    if !ok { failures += 1 }
}
func near(_ a: Float, _ b: Float) -> Bool { abs(a - b) < 0.001 }

let camA = UUID(), camB = UUID(), logo = UUID(), sting = UUID()
let frame = 1.0 / 50

func bank() -> MEState {
    var m = MEState()
    m.programID = camA
    m.previewID = camB
    return m
}

// A 1 s fade, halfway
do {
    var m = bank()
    m.transitionActive = true; m.transitionStart = 10; m.transitionDuration = 1
    let r = m.advance(now: 10.5, frameDuration: frame)
    check(near(r.t, 0.5) && !r.completed, "fade halfway: t = 0.5, still running")
    check(m.programID == camA && m.previewID == camB, "fade halfway: Program and Preview unchanged")
    let w = m.airWeights(t: r.t)
    check(near(w[camA] ?? -1, 0.5) && near(w[camB] ?? -1, 0.5), "fade halfway: both inputs at half volume")
}

// The fade ends
do {
    var m = bank()
    m.transitionActive = true; m.transitionStart = 10; m.transitionDuration = 1
    let r = m.advance(now: 11.0, frameDuration: frame)
    check(r.completed && r.t == 0 && !m.transitionActive, "fade end: completed, t back to 0")
    check(m.programID == camB && m.previewID == camA, "fade end: Program and Preview swapped")
    let w = m.airWeights(t: r.t)
    check(w[camB] == 1 && w[camA] == nil, "fade end: only the new Program is heard")
}

// T-bar held at 30 %: never completes on its own
do {
    var m = bank()
    m.transitionActive = true; m.transitionStart = 0; m.transitionDuration = 1; m.manualT = 0.3
    let r = m.advance(now: 100, frameDuration: frame)
    check(near(r.t, 0.3) && !r.completed && m.programID == camA, "T-bar at 0.3: follows the bar, no swap")
}

// Stinger: swaps once at its cut point
do {
    var m = bank()
    m.stinger = StingerState(slot: 1, id: sting, start: 5, cutMs: 400)
    _ = m.advance(now: 5.3, frameDuration: frame)
    check(m.programID == camA, "stinger before cut point: no swap")
    _ = m.advance(now: 5.4, frameDuration: frame)
    check(m.programID == camB && m.stinger?.cutDone == true, "stinger at cut point: swapped")
    _ = m.advance(now: 5.5, frameDuration: frame)
    check(m.programID == camB, "stinger after cut point: swaps only once")
    check(m.airWeights(t: 0)[sting] == 1, "stinger is heard at full volume")
}

// Overlay 1 fades in over 500 ms (25 frames at 50p)
do {
    var m = bank()
    m.overlays[0].id = logo; m.overlays[0].target = 1
    for _ in 0..<12 { _ = m.advance(now: 0, frameDuration: frame) }
    check(m.overlays[0].alpha > 0.4 && m.overlays[0].alpha < 0.6, "overlay fade: about half after 250 ms")
    check(near(m.airWeights(t: 0)[logo] ?? -1, m.overlays[0].alpha), "overlay volume follows its fade")
    for _ in 0..<20 { _ = m.advance(now: 0, frameDuration: frame) }
    check(m.overlays[0].alpha == 1, "overlay fade: fully in after 500 ms")
    m.overlaySettings[0].effect = .cut
    m.overlays[0].target = 0
    _ = m.advance(now: 0, frameDuration: frame)
    check(m.overlays[0].alpha == 0, "overlay with Cut: gone in one frame")
}

// Fade to black: 1 s
do {
    var m = bank()
    m.ftbTarget = 1
    for _ in 0..<25 { _ = m.advance(now: 0, frameDuration: frame) }
    check(near(m.ftb, 0.5), "FTB: half after 0.5 s")
    for _ in 0..<30 { _ = m.advance(now: 0, frameDuration: frame) }
    check(m.ftb == 1, "FTB: black after 1 s")
}

// On air / visible: what tally and decoding rely on
do {
    var m = bank()
    check(m.isOnAir(camA) && !m.isOnAir(camB), "on air: Program yes, Preview no")
    check(m.visibleIDs() == [camA, camB], "visible: Program and Preview keep decoding")
    m.transitionActive = true
    check(m.isOnAir(camB), "on air: Preview during a transition")
    m.overlays[2].id = logo; m.overlays[2].target = 1
    check(!m.isOnAir(logo) && m.visibleIDs().contains(logo), "overlay switched on: decoding, on air from its first frame")
    _ = m.advance(now: 0, frameDuration: frame)
    check(m.isOnAir(logo), "overlay fading in: on air")
}

// Master Overlays and Master FTB
do {
    var ms = MasterState()
    ms.overlays[1].id = logo; ms.overlays[1].target = 1
    ms.overlaySettings[1].effect = .cut
    ms.ftbTarget = 1
    ms.advance(frameDuration: frame)
    check(ms.overlays[1].alpha == 1 && ms.isOnAir(logo), "Master Overlay 2 with Cut: on in one frame")
    check(ms.airWeights()[logo] == 1, "Master Overlay is heard")
    check(near(ms.ftb, 0.02), "Master FTB moves 1/50 per frame at 50p")
    ms.overlays[1].target = 0
    ms.advance(frameDuration: frame)
    check(!ms.isOnAir(logo) && ms.visibleIDs().isEmpty, "Master Overlay off: not on air, stops decoding")
}

if failures > 0 { print("mixeffects: \(failures) failed"); exit(1) }
print("mixeffects: all checks passed")
