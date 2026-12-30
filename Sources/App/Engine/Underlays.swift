import AppKit
import CoreVideo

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
