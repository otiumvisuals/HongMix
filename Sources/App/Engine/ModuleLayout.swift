import Foundation

/// Modules: compact control columns between the inputs and the audio mixer in the main window (Video Cue,
/// Talent Cue, scoreboard, replay, PTZ). The layout is saved in the project; "make this my default" stores it for
/// new projects. Pure (no UI), so tests/modules runs it standalone.

enum ModuleKind: String, Codable, CaseIterable, Identifiable {
    case videoCue, talentCue, scoreboard, replay, ptz
    var id: String { rawValue }

    var title: String {
        switch self {
        case .videoCue: return "Video Cue"
        case .talentCue: return "Talent Cue"
        case .scoreboard: return "Scoreboard"
        case .replay: return "Replay"
        case .ptz: return "PTZ"
        }
    }

    var symbol: String {
        switch self {
        case .videoCue: return "play.rectangle.on.rectangle"
        case .talentCue: return "text.bubble"
        case .scoreboard: return "sportscourt"
        case .replay: return "gobackward"
        case .ptz: return "video.circle"
        }
    }

    /// Scoreboard and PTZ can be added more than once (two matches, two cameras).
    var allowsSeveral: Bool { self == .scoreboard || self == .ptz }

    /// Narrowest width the module still works at, and its width when added.
    var minWidth: Double {
        switch self {
        case .videoCue: return 250
        case .talentCue: return 240
        case .scoreboard: return 250
        case .replay: return 300
        case .ptz: return 220
        }
    }

    var defaultWidth: Double {
        switch self {
        case .videoCue: return 320
        case .talentCue: return 300
        case .scoreboard: return 320
        case .replay: return 380
        case .ptz: return 260
        }
    }

    /// Built so far (the others follow; the menu shows only these).
    var available: Bool { self == .videoCue }
}

struct ModuleConfig: Codable, Equatable, Identifiable {
    var id = UUID()
    var kind: ModuleKind
    var width: Double
    /// The input a module controls (scoreboard: its title; PTZ: its camera). nil = choose / follow Preview.
    var target: UUID? = nil

    init(kind: ModuleKind) {
        self.kind = kind
        width = kind.defaultWidth
    }

    private enum K: String, CodingKey { case id, kind, width, target }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        kind = try c.decode(ModuleKind.self, forKey: .kind)       // an unknown kind (newer build) drops the module
        width = max(kind.minWidth, (try? c.decode(Double.self, forKey: .width)) ?? kind.defaultWidth)
        target = try? c.decode(UUID.self, forKey: .target)
    }
}

/// The bottom row: modules (left to right) and the mixer width (nil = automatic: just wide enough for its strips).
struct BottomLayout: Codable, Equatable {
    var modules: [ModuleConfig] = []
    var mixerWidth: Double? = nil

    private enum K: String, CodingKey { case modules, mixerWidth }
    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        // modules one by one, so one this build doesn't know doesn't lose the rest
        var list = try? c.nestedUnkeyedContainer(forKey: .modules)
        var out: [ModuleConfig] = []
        while var l = list, !l.isAtEnd {
            if let m = try? l.decode(ModuleConfig.self) { out.append(m) } else { _ = try? l.decode(Skip.self) }
            list = l
        }
        modules = out
        mixerWidth = try? c.decode(Double.self, forKey: .mixerWidth)
    }
    private struct Skip: Decodable {}

    func canAdd(_ k: ModuleKind) -> Bool { k.allowsSeveral || !modules.contains { $0.kind == k } }

    mutating func add(_ k: ModuleKind) {
        guard canAdd(k) else { return }
        modules.append(ModuleConfig(kind: k))
    }

    mutating func remove(_ id: UUID) { modules.removeAll { $0.id == id } }

    /// Moves a module one place left (-1) or right (+1).
    mutating func move(_ id: UUID, by d: Int) {
        guard let i = modules.firstIndex(where: { $0.id == id }) else { return }
        let j = i + d
        guard modules.indices.contains(j) else { return }
        modules.swapAt(i, j)
    }

    // MARK: Default for new projects (UserDefaults)

    static let defaultsKey = "moduleDefaultLayout"

    static func savedDefault(_ d: UserDefaults = .standard) -> BottomLayout {
        guard let data = d.data(forKey: defaultsKey), var l = try? JSONDecoder().decode(BottomLayout.self, from: data) else {
            return BottomLayout()
        }
        l.modules = l.modules.map { var m = $0; m.target = nil; m.id = UUID(); return m }   // targets belong to a project
        return l
    }

    func saveAsDefault(_ d: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { d.set(data, forKey: Self.defaultsKey) }
    }
}

/// Widths of the bottom row. The inputs take what is left; when that falls below their minimum, the modules
/// shrink (towards their minimum, evenly), then the mixer (towards its minimum), and what still doesn't fit
/// scrolls sideways (contentWidth > total).
struct BottomRowWidths: Equatable {
    var inputs: Double
    var modules: [Double]
    var mixer: Double
    var contentWidth: Double

    static let divider = 7.0

    static func solve(total: Double, inputsMin: Double, modules: [(want: Double, min: Double)],
                      mixer: (want: Double, min: Double)?, inputsFixed: Double? = nil) -> BottomRowWidths {
        let dividers = Double(modules.count + (mixer == nil ? 0 : 1)) * divider
        var mods = modules.map { max($0.min, $0.want) }
        var mix = mixer.map { max($0.min, $0.want) } ?? 0
        let inputsWant = inputsFixed ?? inputsMin
        func rest() -> Double { total - dividers - mods.reduce(0, +) - mix }

        var short = inputsWant - rest()
        if short > 0 {
            // modules give up room, evenly, each down to its minimum
            var room = zip(mods, modules).map { $0 - $1.min }
            while short > 0.001, room.contains(where: { $0 > 0.001 }) {
                let open = room.indices.filter { room[$0] > 0.001 }
                let share = short / Double(open.count)
                for i in open {
                    let take = min(share, room[i])
                    mods[i] -= take; room[i] -= take; short -= take
                }
            }
        }
        if short > 0, let m = mixer {
            let take = min(short, mix - m.min)
            mix -= take; short -= take
        }
        // inputs: everything left (a fixed width when docked left, the rest becomes empty room)
        let left = rest()
        let inputs = inputsFixed.map { min(max($0, inputsMin), max(inputsMin, left)) } ?? max(inputsMin, left)
        let content = inputs + mods.reduce(0, +) + mix + dividers
        return BottomRowWidths(inputs: inputs, modules: mods, mixer: mix, contentWidth: max(total, content))
    }
}
