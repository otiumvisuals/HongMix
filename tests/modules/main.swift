// Standalone check of the module layout (bash tests/modules/run.sh).
import Foundation

var failures = 0
func check(_ ok: Bool, _ msg: String) { if !ok { failures += 1; print("FAIL: \(msg)") } }
func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.01 }
let dv = BottomRowWidths.divider

// wide window: modules and mixer get what they want, inputs the rest
var w = BottomRowWidths.solve(total: 2000, inputsMin: 300, modules: [(320, 250), (260, 220)], mixer: (400, 340))
check(near(w.inputs, 2000 - 320 - 260 - 400 - 3 * dv) && w.modules == [320, 260] && w.mixer == 400 && w.contentWidth == 2000,
      "wide: inputs take the rest")

// narrower: inputs shrink to their minimum first, then the modules shrink evenly
w = BottomRowWidths.solve(total: 1300, inputsMin: 300, modules: [(320, 250), (260, 220)], mixer: (400, 340))
// room for modules = 1300 - 21 - 400 - 300 = 579 → short 1; 300 → each gives 0.5
check(near(w.inputs, 300) && near(w.modules[0] + w.modules[1], 579) && w.mixer == 400 && w.contentWidth == 1300,
      "inputs at minimum, modules give the rest: \(w)")
w = BottomRowWidths.solve(total: 1200, inputsMin: 300, modules: [(320, 250), (260, 220)], mixer: (400, 340))
check(near(w.modules[1], 220) && near(w.modules[0], 1200 - 21 - 400 - 300 - 220), "module 2 stops at its minimum: \(w)")

// then the mixer shrinks, last
w = BottomRowWidths.solve(total: 1150, inputsMin: 300, modules: [(320, 250), (260, 220)], mixer: (400, 340))
check(w.modules == [250, 220] && near(w.mixer, 1150 - 21 - 300 - 470) && w.contentWidth == 1150, "mixer shrinks last: \(w)")

// too narrow for all minimums: scrolls
w = BottomRowWidths.solve(total: 900, inputsMin: 300, modules: [(320, 250), (260, 220)], mixer: (400, 340))
check(w.inputs == 300 && w.modules == [250, 220] && w.mixer == 340 && near(w.contentWidth, 300 + 470 + 340 + 21), "scrolls: \(w)")

// no modules: as before (inputs | mixer)
w = BottomRowWidths.solve(total: 1500, inputsMin: 300, modules: [], mixer: (400, 340))
check(near(w.inputs, 1500 - 400 - dv) && w.modules.isEmpty, "no modules")
w = BottomRowWidths.solve(total: 1500, inputsMin: 300, modules: [(320, 250)], mixer: nil)
check(near(w.inputs, 1500 - 320 - dv) && w.mixer == 0, "mixer hidden")

// inputs docked left: fixed width, the rest is empty room
w = BottomRowWidths.solve(total: 1500, inputsMin: 300, modules: [(320, 250)], mixer: (400, 340), inputsFixed: 360)
check(w.inputs == 360 && w.modules == [320] && w.contentWidth == 1500, "docked inputs keep their width")

// layout model
var l = BottomLayout()
l.add(.videoCue); l.add(.videoCue); l.add(.ptz); l.add(.ptz)
check(l.modules.map(\.kind) == [.videoCue, .ptz, .ptz], "Video Cue once, PTZ several")
check(l.modules[0].width == ModuleKind.videoCue.defaultWidth, "default width")
let ptz2 = l.modules[2].id
l.move(ptz2, by: 1); check(l.modules[2].id == ptz2, "move out of range does nothing")
l.move(ptz2, by: -1); check(l.modules[1].id == ptz2, "move left")
l.remove(ptz2); check(l.modules.count == 2 && l.canAdd(.ptz) && !l.canAdd(.videoCue), "remove")

// coding: round trip, older projects (no layout), unknown kinds from newer builds, too narrow widths
l.mixerWidth = 420
let data = try! JSONEncoder().encode(l)
check(try! JSONDecoder().decode(BottomLayout.self, from: data) == l, "round trip")
let future = #"{"modules":[{"kind":"hologram","width":300},{"kind":"videoCue","width":10}],"mixerWidth":null}"#
let f = try! JSONDecoder().decode(BottomLayout.self, from: future.data(using: .utf8)!)
check(f.modules.map(\.kind) == [.videoCue] && f.modules[0].width == ModuleKind.videoCue.minWidth && f.mixerWidth == nil,
      "unknown module skipped, width at least the minimum")

// default for new projects
let ud = UserDefaults(suiteName: "hongmix-modules-test-\(getpid())")!
check(BottomLayout.savedDefault(ud).modules.isEmpty, "no default: empty")
var withTarget = l; withTarget.modules[0].target = UUID()
withTarget.saveAsDefault(ud)
let back = BottomLayout.savedDefault(ud)
check(back.modules.map(\.kind) == l.modules.map(\.kind) && back.modules.allSatisfy { $0.target == nil } && back.mixerWidth == 420,
      "default keeps kinds and widths, not the project's inputs")
ud.removePersistentDomain(forName: "hongmix-modules-test-\(getpid())")

if failures == 0 { print("modules test: PASS") } else { print("modules test: \(failures) FAILED"); exit(1) }
