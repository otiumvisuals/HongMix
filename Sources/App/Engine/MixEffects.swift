import Foundation
import QuartzCore

/// Transition effects.
enum TransitionType: String, Codable, CaseIterable, Identifiable {
    case fade, merge, wipe, slide, fly, crossZoom, zoom, dip

    var id: String { rawValue }
    var label: String {
        switch self {
        case .fade: return "Fade"
        case .merge: return "Merge"
        case .wipe: return "Wipe"
        case .slide: return "Slide"
        case .fly: return "Fly"
        case .crossZoom: return "CrossZoom"
        case .zoom: return "Zoom"
        case .dip: return "FadeToBlack"
        }
    }
    var shaderCode: Int32 {
        switch self {
        case .fade: return 1
        case .wipe: return 2
        case .slide: return 3
        case .dip: return 4
        case .merge: return 5
        case .fly: return 6
        case .crossZoom: return 7
        case .zoom: return 8
        }
    }
    static func named(_ s: String) -> TransitionType? {
        allCases.first { $0.label.caseInsensitiveCompare(s) == .orderedSame || $0.rawValue.caseInsensitiveCompare(s) == .orderedSame }
    }
}

enum OverlayEffect: String, Codable, CaseIterable, Identifiable {
    case cut, fade, zoom, slide
    var id: String { rawValue }
    var label: String {
        switch self {
        case .cut: return "Cut"
        case .fade: return "Fade"
        case .zoom: return "Zoom"
        case .slide: return "Slide"
        }
    }
}

struct OverlaySettings: Codable, Equatable {
    var effect: OverlayEffect = .fade
    var durationMs: Int = 500
    var autoCloseSeconds: Double = 0    // 0 = stays until turned off
    var pip = false                     // Picture-in-Picture (else full screen)
    var pipX: Float = 0.9               // pan (-2…2)
    var pipY: Float = 0.9
    var pipZoom: Float = 0.33

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = OverlaySettings()
        effect = c.value(.effect, d.effect)
        durationMs = c.value(.durationMs, d.durationMs)
        autoCloseSeconds = c.value(.autoCloseSeconds, d.autoCloseSeconds)
        pip = c.value(.pip, d.pip)
        pipX = c.value(.pipX, d.pipX)
        pipY = c.value(.pipY, d.pipY)
        pipZoom = c.value(.pipZoom, d.pipZoom)
    }
}

struct OverlayState {
    var id: UUID?
    var target: Float = 0
    var alpha: Float = 0
}

struct StingerState {
    var slot: Int
    var id: UUID
    var start: CFTimeInterval
    var cutMs: Int
    var cutDone = false
}

/// State shared between the UI (main thread) and the render thread. Guarded by `SwitcherEngine.stateLock`.
/// One mix/effects bank: what is on Program and Preview, its transition, overlays, fade to black and stinger.
/// ME 1 is the main switcher; a second ME renders the same inputs with its own state.
struct MEState {
    var programID: UUID?
    var previewID: UUID?
    var transition: TransitionType = .fade
    var transitionActive = false
    var transitionStart: CFTimeInterval = 0
    var transitionDuration: Double = 1.0
    var manualT: Float? = nil
    var overlays = [OverlayState](repeating: OverlayState(), count: 8)
    var overlaySettings = [OverlaySettings](repeating: OverlaySettings(), count: 8)
    var ftbTarget: Float = 0
    var ftb: Float = 0
    var stinger: StingerState? = nil
}

extension MEState {
    /// Moves this ME on by one frame: the running transition (swapping Program and Preview at its end), the
    /// stinger's cut point, overlay fades and fade to black. Returns the transition position for this frame
    /// and whether the transition finished in it.
    mutating func advance(now: CFTimeInterval, frameDuration: Double) -> (t: Float, completed: Bool) {
        var completed = false
        var t: Float = 0
        if transitionActive {
            if let m = manualT {
                t = m
            } else {
                t = Float((now - transitionStart) / transitionDuration)
                if t >= 1 {
                    swap(&programID, &previewID)
                    transitionActive = false
                    completed = true
                    t = 0
                }
            }
        }
        if var sg = stinger, !sg.cutDone, (now - sg.start) * 1000 >= Double(sg.cutMs) {
            swap(&programID, &previewID)
            sg.cutDone = true
            stinger = sg
        }
        for i in 0..<overlays.count {
            let os = overlaySettings[i]
            let step: Float = (os.effect == .cut || os.durationMs <= 0) ? 1 : Float(frameDuration * 1000 / Double(os.durationMs))
            var o = overlays[i]
            if o.alpha < o.target { o.alpha = min(o.target, o.alpha + step) }
            if o.alpha > o.target { o.alpha = max(o.target, o.alpha - step) }
            overlays[i] = o
        }
        let ftbStep = Float(frameDuration / 1.0)
        if ftb < ftbTarget { ftb = min(ftbTarget, ftb + ftbStep) }
        if ftb > ftbTarget { ftb = max(ftbTarget, ftb - ftbStep) }
        return (t, completed)
    }

    /// Audio follow video: how loud each input this ME has on air should be (0–1), at transition position `t`.
    func airWeights(t: Float) -> [UUID: Float] {
        var weights: [UUID: Float] = [:]
        if let a = programID { weights[a] = transitionActive ? (1 - t) : 1 }
        if transitionActive, let b = previewID { weights[b] = max(weights[b] ?? 0, t) }
        for o in overlays where o.alpha > 0 {
            if let id = o.id { weights[id] = max(weights[id] ?? 0, o.alpha) }
        }
        if let sg = stinger { weights[sg.id] = 1 }
        return weights
    }
}
