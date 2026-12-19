import Foundation

var failed = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "  ok  \(what)" : "  FAIL \(what)"); if !ok { failed += 1 } }

// clip ranges
let point = ClipMarker(time: 100, category: 0)
check(ClipMath.range(point, pre: 5, post: 8, duration: 600) == 95...108, "moment: pre / post around it")
check(ClipMath.range(ClipMarker(time: 2, category: 0), pre: 5, post: 5, duration: 600) == 0...7, "moment near the start: clamped at 0")
check(ClipMath.range(ClipMarker(time: 598, category: 0), pre: 5, post: 5, duration: 600) == 593...600, "moment near the end: clamped at the end")
check(ClipMath.range(ClipMarker(time: 10, end: 25, category: 1), pre: 5, post: 5, duration: 600) == 10...25, "clip: exactly In–Out")
check(ClipMath.range(ClipMarker(time: 700, category: 0), pre: 5, post: 5, duration: 600) == nil, "marker past the end: nothing")
check(!ClipMarker(time: 10, end: 10, category: 0).isRange, "In = Out is a moment")

// growing file
check(!ClipMath.ready(end: 99, duration: 100, growing: true), "live: the last seconds wait")
check(ClipMath.ready(end: 97, duration: 100, growing: true), "live: far enough behind")
check(ClipMath.ready(end: 100, duration: 100, growing: false), "finished file: right away")

// names
check(ClipMath.clock(3723.9) == "1:02:03", "clock h:mm:ss")
check(ClipMath.clock(83) == "1:23", "clock m:ss")
check(ClipMath.fileName(recording: "HongMix_1", category: "Goal", time: 754, note: "  nr 7 / header ", ext: "mov")
      == "HongMix_1_Goal_12-34_nr 7   header.mov", "file name: note cleaned, slash replaced")
check(ClipMath.fileName(recording: "R", category: "A:B", time: 0, note: "", ext: "mp4") == "R_A B_0-00.mp4", "file name: no note, colon replaced")
let v = ClipMath.verticalCrop(width: 1920, height: 1080, x: 0.5)
check(v.width == 608 && v.origin == 656, "9:16 from 1080p centred: 608 wide at 656")
check(ClipMath.verticalCrop(width: 1920, height: 1080, x: 0).origin == 0 && ClipMath.verticalCrop(width: 1920, height: 1080, x: 1).origin == 1312, "9:16 left / right edge")
check(ClipMath.verticalCrop(width: 3840, height: 2160, x: 0.5).width == 1216, "9:16 from 4K: 1216 wide")

// categories
let defs = (1...9).map { "C\($0)" }
check(ClipCategories.names(saved: "", defaults: defs) == defs, "no saved names: defaults")
let raw = ClipCategories.renamed(2, to: "Goal", saved: "")
check(ClipCategories.names(saved: raw, defaults: defs)[2] == "Goal" && ClipCategories.names(saved: raw, defaults: defs)[0] == "C1", "rename one, others stay")
let names = ClipCategories.names(saved: raw, defaults: defs)
check(ClipCategories.index(of: "3", names: names) == 2 && ClipCategories.index(of: "goal", names: names) == 2, "API value: number or name")
check(ClipCategories.index(of: "10", names: names) == nil && ClipCategories.index(of: "nope", names: names) == nil, "API value: unknown")

// sidecar round trip
let dir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : NSTemporaryDirectory())
let rec = dir.appendingPathComponent("rec.mov")
let ms = [ClipMarker(time: 50, category: 3, note: "b"), ClipMarker(time: 5, end: 9, category: 0, note: "a")]
check(ClipMarkerFile.save(ms, for: rec), "sidecar saved")
let back = ClipMarkerFile.load(rec)
check(back.count == 2 && back[0].time == 5 && back[0].end == 9 && back[1].note == "b", "sidecar loads sorted with clip ends")
check(ClipMarkerFile.load(dir.appendingPathComponent("none.mov")).isEmpty, "no sidecar: no markers")

// editor files
check(EditMarkers.frameDuration(fps: 29.97) == (1001, 30000) && EditMarkers.frameDuration(fps: 25) == (1, 25), "frame durations")
check(EditMarkers.timebase(fps: 59.94) == (60, true) && EditMarkers.timebase(fps: 50) == (50, false), "xmeml timebase")
check(EditMarkers.frames(10, fps: 29.97) == 300 && EditMarkers.frames(1, fps: 25) == 25, "seconds → frames")
let media = EditMarkers.Media(url: URL(fileURLWithPath: "/Volumes/Rec/Show & Co.mov"), duration: 60, fps: 25, width: 1920, height: 1080)
let mk = [ClipMarker(time: 2, category: 0, note: "<goal>"), ClipMarker(time: 10, end: 14, category: 1)]
let fx = EditMarkers.fcpxml(media, markers: mk, names: defs)
check(fx.contains("<marker start=\"50/25s\" duration=\"1/25s\" value=\"C1: &lt;goal&gt;\"/>"), "FCPXML moment marker at frame 50, escaped")
check(fx.contains("<marker start=\"250/25s\" duration=\"100/25s\" value=\"C2\"/>"), "FCPXML clip marker with its length")
check(fx.contains("src=\"file:///Volumes/Rec/Show%20&amp;%20Co.mov\""), "FCPXML media path")
let xm = EditMarkers.xmeml(media, markers: mk, names: defs)
check(xm.contains("<in>50</in><out>-1</out>") && xm.contains("<in>250</in><out>350</out>"), "xmeml markers in / out")
check(xm.contains("<pathurl>file://localhost/Volumes/Rec/Show%20&amp;%20Co.mov</pathurl>"), "xmeml path")
for (n, s) in [("fcpxml", fx), ("xml", xm)] {
    let u = dir.appendingPathComponent("t.\(n)"); try? s.write(to: u, atomically: true, encoding: .utf8)
    check(XMLParser(contentsOf: u)?.parse() == true, "\(n) is well-formed XML")
}

print(failed == 0 ? "ALL PASS" : "\(failed) FAILED")
exit(failed == 0 ? 0 : 1)
