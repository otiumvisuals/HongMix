import Foundation

// Joining recording parts after a crash: a data-loss path (parts go to the Trash), so every way it can go wrong
// must leave the parts where they are.
var failures = 0
func check(_ ok: Bool, _ msg: String) { if !ok { failures += 1; print("FAIL: \(msg)") } }

let fm = FileManager.default
let dir = NSTemporaryDirectory() + "hm-crashjoin-\(getpid())/"
func fresh() { try? fm.removeItem(atPath: dir); try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true) }
func write(_ name: String, _ bytes: Int) -> String { let p = dir + name; fm.createFile(atPath: p, contents: Data(repeating: 7, count: bytes)); return p }
func size(_ p: String) -> Int { ((try? fm.attributesOfItem(atPath: p)[.size]) as? NSNumber)?.intValue ?? -1 }
var discarded: [String] = []
let discard: (String) -> Void = { discarded.append($0); try? fm.removeItem(atPath: $0) }
let log: (String) -> Void = { _ in }

// when
check(CrashJoin.decide(partsBytes: 10_000, freeBytes: 1_000_000, outputsRunning: true) == .waitForOutputs, "an output runs: wait (a join rewrites the whole recording)")
check(CrashJoin.decide(partsBytes: 10_000, freeBytes: 1_000_000, outputsRunning: false) == .now, "nothing runs, room enough: join")
check(CrashJoin.decide(partsBytes: 10_000, freeBytes: 10_000, outputsRunning: false) == .notEnoughSpace, "free space = parts: not enough (the joined copy needs the room)")
check(CrashJoin.decide(partsBytes: 10_000, freeBytes: 11_500, outputsRunning: false) == .now, "parts + 10 % free: join")

// joined file checks out: parts discarded, first path holds the joined file
fresh(); discarded = []
var a = write("rec.mp4", 600), b = write("rec_part2.mp4", 400)
var seen: [String] = []
var ok = CrashJoin.join([a, b], concat: { parts, tmp in seen = parts; fm.createFile(atPath: tmp, contents: Data(count: 1000)); return nil }, discard: discard, log: log)
check(ok && seen == [a, b], "joined")
check(size(a) == 1000 && !fm.fileExists(atPath: b) && discarded.count == 2, "first path holds the joined file, parts discarded")
check(((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.contains(".joining.") }.isEmpty, "no temp file left")

// joined file too small: parts kept, temp removed
fresh(); discarded = []
a = write("rec.mp4", 600); b = write("rec_part2.mp4", 400)
ok = CrashJoin.join([a, b], concat: { _, tmp in fm.createFile(atPath: tmp, contents: Data(count: 900)); return nil }, discard: discard, log: log)
check(!ok && size(a) == 600 && size(b) == 400 && discarded.isEmpty, "joined file under 95 %: parts kept")
check(((try? fm.contentsOfDirectory(atPath: dir)) ?? []).count == 2, "too small: temp file removed")

// remux failed: parts kept, temp removed
fresh(); discarded = []
a = write("rec.mp4", 600); b = write("rec_part2.mp4", 400)
ok = CrashJoin.join([a, b], concat: { _, tmp in fm.createFile(atPath: tmp, contents: Data(count: 5)); return "other streams" }, discard: discard, log: log)
check(!ok && size(a) == 600 && size(b) == 400 && discarded.isEmpty, "remux failed: parts kept")
check(((try? fm.contentsOfDirectory(atPath: dir)) ?? []).count == 2, "failed: temp file removed")

// a missing part is left out, the others join
fresh(); discarded = []
a = write("rec.mp4", 600); let c = write("rec_part3.mp4", 400)
ok = CrashJoin.join([a, dir + "rec_part2.mp4", c], concat: { parts, tmp in seen = parts; fm.createFile(atPath: tmp, contents: Data(count: 1000)); return nil }, discard: discard, log: log)
check(ok && seen == [a, c], "missing part skipped")

// one part left: nothing to join, nothing discarded
fresh(); discarded = []
a = write("rec.mp4", 600)
var called = false
ok = CrashJoin.join([a, dir + "gone.mp4"], concat: { _, _ in called = true; return nil }, discard: discard, log: log)
check(ok && !called && size(a) == 600 && discarded.isEmpty, "a single part is never discarded")

// only this recording's own parts ("<first>_partN.<ext>" next to it): a stray or edited crash-resume.json
// must never send other files to the Trash
fresh(); discarded = []
a = write("rec.mp4", 600)
let other = write("holiday.mp4", 400)
called = false
ok = CrashJoin.join([a, other], concat: { _, tmp in called = true; fm.createFile(atPath: tmp, contents: Data(count: 1000)); return nil }, discard: discard, log: log)
check(!ok && !called && discarded.isEmpty && size(other) == 400, "a file that isn't a part of this recording: refused, nothing discarded")
check(CrashJoin.isOwnPart("/r/show_part2.mov", of: "/r/show.mov") && CrashJoin.isOwnPart("/r/show_part12.mov", of: "/r/show.mov"), "parts recognised")
check(!CrashJoin.isOwnPart("/x/show_part2.mov", of: "/r/show.mov") && !CrashJoin.isOwnPart("/r/show_part2.mp4", of: "/r/show.mov")
      && !CrashJoin.isOwnPart("/r/show_partx.mov", of: "/r/show.mov") && !CrashJoin.isOwnPart("/r/show2_part2.mov", of: "/r/show.mov"), "other folder, extension or name refused")

try? fm.removeItem(atPath: dir)
if failures == 0 { print("crashjoin: all checks passed") } else { print("crashjoin: \(failures) failed"); exit(1) }
