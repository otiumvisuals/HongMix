import SwiftUI
import AVFoundation
import AppKit

/// Tools › Clip Studio: the recording file in a player with a timeline of the whole show, markers by category
/// (keys 1–9), clips with I / O, a list to filter, name and export them. Window only: never on air.
/// Keys: Space play / pause, ← → 1 s (⇧ 10 s), , . one frame, 1–9 marker (a clip after I), I in point, Esc clear, L live.
struct ClipStudioWindow: View {
    @Environment(SwitcherEngine.self) private var engine
    @ObservedObject private var cs = ClipStudio.shared
    @AppStorage(ClipCategories.key) private var categoriesRaw = ""
    @AppStorage("clipStudioPre") private var pre = 5.0
    @AppStorage("clipStudioPost") private var post = 5.0
    @AppStorage("clipStudioVertical") private var vertical = false
    @AppStorage("clipStudioCropX") private var cropX = 0.5
    @ViewState private var inPoint: Double? = nil
    @ViewState private var zoom = 0            // 0 = whole file, 1 = 10 min, 2 = 1 min
    @ViewState private var filter: Int? = nil
    @ViewState private var selected: Set<UUID> = []
    @ViewState private var renaming: Int? = nil
    @ViewState private var renameText = ""

    private var names: [String] { let _ = categoriesRaw; return ClipStudio.categoryNames }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 8) {
                header
                ZStack {
                    Color.black
                    ClipPlayerView(player: cs.player)
                    if vertical { VerticalFrame(x: cropX, size: cs.videoSize) }
                    if cs.url == nil {
                        Text(L("녹화 중인 파일이나 이전 녹화를 여세요."))
                            .foregroundColor(.secondary).font(.system(size: 13))
                    }
                }
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                transport
                ClipTimeline(duration: cs.duration, time: cs.time, markers: cs.markers, inPoint: inPoint, zoom: zoom,
                             color: Self.color) { cs.seek($0) }
                    .frame(height: 46)
                categoryKeys
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(minWidth: 560)
            Divider()
            list.frame(width: 380)
        }
        .frame(minWidth: 960, minHeight: 620)
        .background(Theme.window)
        .background(ClipKeys(handle: key))
        .toolWindow("clipstudio")
        .onAppear { cs.attach(engine) }
        .onDisappear { cs.detach() }
    }

    static func color(_ i: Int) -> Color {
        let c: [Color] = [.yellow, .green, .blue, .purple, .orange, .red, .pink, .cyan, .gray]
        return c[max(0, min(c.count - 1, i))]
    }

    // MARK: header

    private var header: some View {
        HStack(spacing: 8) {
            Menu {
                if !cs.live.isEmpty {
                    Section(L("지금 녹화 중")) {
                        ForEach(cs.live, id: \.url) { r in Button("● \(r.name) — \(r.url.lastPathComponent)") { open(r.url) } }
                    }
                }
                Button(L("녹화 파일 열기…")) { cs.openFile() }
            } label: {
                Text(cs.url?.lastPathComponent ?? L("파일 선택"))
            }
            .frame(maxWidth: 360)
            if cs.growing {
                if cs.behindLive < 4 {
                    Text("LIVE").font(.system(size: 11, weight: .heavy)).foregroundColor(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2).background(Theme.live, in: Capsule())
                } else {
                    Text(Lf("라이브보다 %@ 늦음", ClipMath.clock(cs.behindLive))).font(.system(size: 11, weight: .semibold)).foregroundColor(.orange)
                    Button(L("라이브로 (L)")) { cs.toLive() }
                }
            } else if cs.url != nil {
                Text(L("녹화 끝남")).font(.system(size: 11)).foregroundColor(.secondary)
            }
            Spacer()
            Toggle(isOn: $cs.listen) { Image(systemName: cs.listen ? "headphones" : "speaker.slash") }
                .toggleStyle(.button)
                .help(L("헤드폰 출력으로 듣기 (Program이나 시스템 출력으로는 나가지 않습니다)"))
        }
    }

    // MARK: transport

    private var transport: some View {
        HStack(spacing: 6) {
            Group {
                Button { cs.step(-10) } label: { Image(systemName: "gobackward.10") }
                Button { cs.step(-1 / cs.fps) } label: { Image(systemName: "backward.frame") }
                Button { cs.playPause() } label: { Image(systemName: cs.playing ? "pause.fill" : "play.fill").frame(width: 22) }
                Button { cs.step(1 / cs.fps) } label: { Image(systemName: "forward.frame") }
                Button { cs.step(10) } label: { Image(systemName: "goforward.10") }
            }
            .buttonStyle(.bordered)
            Text("\(ClipMath.clock(cs.time)) / \(ClipMath.clock(cs.duration))")
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .padding(.leading, 6)
            Spacer()
            Picker("", selection: $zoom) {
                Text(L("전체")).tag(0); Text(L("10분")).tag(1); Text(L("1분")).tag(2)
            }
            .pickerStyle(.segmented).frame(width: 170).labelsHidden()
        }
        .disabled(cs.url == nil)
    }

    // MARK: category keys

    private var categoryKeys: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button(inPoint == nil ? L("I · 클립 시작") : Lf("I · 시작 %@", ClipMath.clock(inPoint ?? 0))) { inPoint = cs.time }
                if inPoint != nil { Button(L("취소")) { inPoint = nil } }
                Text(inPoint == nil ? L("숫자 키 = 지금 위치에 마커") : L("숫자 키 = 시작부터 지금까지 클립"))
                    .font(.system(size: 11)).foregroundColor(.secondary)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                ForEach(0..<ClipCategories.count, id: \.self) { i in
                    Button { mark(i) } label: {
                        HStack(spacing: 6) {
                            Text("\(i + 1)").font(.system(size: 11, weight: .heavy, design: .monospaced))
                            Circle().fill(Self.color(i)).frame(width: 8, height: 8)
                            Text(names[i]).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8).frame(height: 26)
                        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .contextMenu { Button(L("이름 바꾸기…")) { renameText = names[i]; renaming = i } }
                    .popover(isPresented: Binding(get: { renaming == i }, set: { if !$0 { renaming = nil } })) {
                        HStack {
                            TextField(L("분류 이름"), text: $renameText).frame(width: 180)
                                .onSubmit { rename(i) }
                            Button(L("확인")) { rename(i) }
                        }.padding(10)
                    }
                }
            }
        }
        .disabled(cs.url == nil)
    }

    private func rename(_ i: Int) {
        categoriesRaw = ClipCategories.renamed(i, to: renameText, saved: categoriesRaw)
        renaming = nil
    }

    private func mark(_ i: Int) {
        cs.addMarker(category: i, inPoint: inPoint)
        inPoint = nil
    }

    private func open(_ u: URL) { inPoint = nil; selected = []; cs.open(u) }

    // MARK: list

    private var shown: [ClipMarker] { cs.markers.filter { filter == nil || $0.category == filter } }

    private var list: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    chip(nil, L("전체"), cs.markers.count)
                    ForEach(0..<ClipCategories.count, id: \.self) { i in
                        let n = cs.markers.filter { $0.category == i }.count
                        if n > 0 { chip(i, names[i], n) }
                    }
                }.padding(8)
            }
            Divider()
            if cs.markers.isEmpty {
                Text(L("아직 마커가 없습니다. 숫자 키 1–9나 Stream Deck(ClipMarker)으로 표시하세요."))
                    .font(.system(size: 12)).foregroundColor(.secondary).multilineTextAlignment(.center).padding(24)
                Spacer()
            } else {
                List {
                    ForEach(shown) { m in row(m) }
                }
                .listStyle(.plain)
            }
            Divider()
            exportBar.padding(10)
        }
    }

    private func chip(_ cat: Int?, _ title: String, _ n: Int) -> some View {
        Button { filter = cat; selected = [] } label: {
            HStack(spacing: 4) {
                if let cat { Circle().fill(Self.color(cat)).frame(width: 7, height: 7) }
                Text("\(title) \(n)").font(.system(size: 11, weight: filter == cat ? .bold : .regular))
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(filter == cat ? Color.white.opacity(0.16) : Color.white.opacity(0.05), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func row(_ m: ClipMarker) -> some View {
        let idx = cs.markers.firstIndex { $0.id == m.id }
        return HStack(spacing: 6) {
            Toggle("", isOn: Binding(get: { selected.contains(m.id) },
                                     set: { if $0 { selected.insert(m.id) } else { selected.remove(m.id) } })).labelsHidden()
            Circle().fill(Self.color(m.category)).frame(width: 9, height: 9)
            Button {
                cs.seek(m.time)
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(m.isRange ? "\(ClipMath.clock(m.time))–\(ClipMath.clock(m.end ?? m.time))" : ClipMath.clock(m.time))
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    Text(names[max(0, min(names.count - 1, m.category))]).font(.system(size: 10)).foregroundColor(.secondary)
                }
                .frame(width: 110, alignment: .leading)
            }
            .buttonStyle(.plain)
            .help(L("여기로 이동"))
            if let idx {
                TextField(L("메모"), text: Binding(get: { cs.markers.indices.contains(idx) ? cs.markers[idx].note : "" },
                                                 set: { v in if let k = cs.markers.firstIndex(where: { $0.id == m.id }) { cs.markers[k].note = v } }))
                    .textFieldStyle(.roundedBorder).font(.system(size: 11))
            }
            if let s = cs.exportStatus[m.id] { Text(s).font(.system(size: 10)).foregroundColor(.secondary).lineLimit(1) }
            Button { cs.export([m], pre: pre, post: post, vertical: vertical, cropX: cropX) } label: { Image(systemName: "square.and.arrow.up") }
                .buttonStyle(.borderless).help(L("이 클립 내보내기"))
            Button { cs.markers.removeAll { $0.id == m.id }; selected.remove(m.id) } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless).help(L("마커 삭제"))
        }
    }

    private var exportBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Stepper(Lf("앞 %@초", "\(Int(pre))"), value: $pre, in: 0...60)
                Stepper(Lf("뒤 %@초", "\(Int(post))"), value: $post, in: 0...60)
            }
            .font(.system(size: 11))
            HStack(spacing: 8) {
                Picker("", selection: $vertical) {
                    Text(L("녹화 그대로")).tag(false); Text("9:16").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 170)
                if vertical {
                    Slider(value: $cropX, in: 0...1).help(L("9:16 틀의 가로 위치"))
                }
            }
            HStack(spacing: 8) {
                let picked = shown.filter { selected.contains($0.id) }
                Button(picked.isEmpty ? Lf("보이는 것 모두 내보내기 (%@)", "\(shown.count)") : Lf("선택한 것 내보내기 (%@)", "\(picked.count)")) {
                    cs.export(picked.isEmpty ? shown : picked, pre: pre, post: post, vertical: vertical, cropX: cropX)
                }
                .disabled(shown.isEmpty)
                Menu(L("편집용 마커")) {
                    Button("Final Cut Pro (FCPXML)") { cs.exportEditMarkers(premiere: false) }
                    Button("Premiere Pro / DaVinci Resolve (XML)") { cs.exportEditMarkers(premiere: true) }
                }
                .disabled(cs.markers.isEmpty)
                .fixedSize()
                Spacer()
                Button { cs.revealExports() } label: { Image(systemName: "folder") }.help(L("클립 폴더 보기"))
                    .disabled(cs.url == nil)
            }
            if !cs.message.isEmpty || cs.saveFailed {
                Text(cs.saveFailed ? L("마커 파일을 저장할 수 없습니다 (읽기 전용 위치?).") : cs.message)
                    .font(.system(size: 11)).foregroundColor(cs.saveFailed ? .orange : .secondary).lineLimit(2)
            }
            Text(L("내보낸 클립은 녹화 옆 Clips 폴더에 저장됩니다. '녹화 그대로'는 다시 인코딩하지 않아 빠르고 가볍습니다."))
                .font(.system(size: 10)).foregroundColor(.secondary)
        }
    }

    // MARK: keys

    private func key(_ e: NSEvent) -> Bool {
        guard cs.url != nil else { return false }
        let shift = e.modifierFlags.contains(.shift)
        switch e.keyCode {
        case 49: cs.playPause()
        case 123: cs.step(shift ? -10 : -1)
        case 124: cs.step(shift ? 10 : 1)
        case 53: inPoint = nil
        default:
            switch e.charactersIgnoringModifiers?.lowercased() {
            case "i": inPoint = cs.time
            case "l": cs.toLive()
            case ",": cs.step(-1 / cs.fps)
            case ".": cs.step(1 / cs.fps)
            case let c? where Int(c).map({ (1...9).contains($0) }) == true: mark(Int(c)! - 1)
            default: return false
            }
        }
        return true
    }
}

/// The player's picture (an AVPlayerLayer, aspect-fit).
private struct ClipPlayerView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        v.wantsLayer = true
        let l = AVPlayerLayer(player: player)
        l.videoGravity = .resizeAspect
        l.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        v.layer = l
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}
}

/// The 9:16 frame on the picture: outside it dimmed.
private struct VerticalFrame: View {
    let x: Double
    let size: CGSize
    var body: some View {
        GeometryReader { g in
            let crop = ClipMath.verticalCrop(width: size.width, height: size.height, x: x)
            let s = g.size.width / max(1, size.width)
            let left = crop.origin * s, w = crop.width * s
            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.55).frame(width: left)
                Color.black.opacity(0.55).frame(width: max(0, g.size.width - left - w)).offset(x: left + w)
                Rectangle().stroke(Color.white.opacity(0.9), lineWidth: 1.5).frame(width: w).offset(x: left)
            }
        }
        .allowsHitTesting(false)
    }
}

/// The timeline: markers (ticks, clips as bars), the I point, the play head. Click / drag to move.
/// Zoomed (10 min / 1 min) it shows that much around the play head.
private struct ClipTimeline: View {
    let duration: Double
    let time: Double
    let markers: [ClipMarker]
    let inPoint: Double?
    let zoom: Int
    let color: (Int) -> Color
    let seek: (Double) -> Void

    private var window: ClosedRange<Double> {
        let span = [duration, 600, 60][min(2, max(0, zoom))]
        guard span < duration, duration > 0 else { return 0...max(duration, 1) }
        let lo = min(max(0, time - span / 2), duration - span)
        return lo...(lo + span)
    }

    var body: some View {
        GeometryReader { g in
            let w = window, W = g.size.width, H = g.size.height
            let x = { (t: Double) in (t - w.lowerBound) / max(0.001, w.upperBound - w.lowerBound) * W }
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.06))
                if time > w.lowerBound {
                    Rectangle().fill(Color.white.opacity(0.08)).frame(width: max(0, min(W, x(time))))
                }
                ForEach(markers) { m in
                    if m.isRange, let e = m.end, e > w.lowerBound, m.time < w.upperBound {
                        Rectangle().fill(color(m.category).opacity(0.45))
                            .frame(width: max(2, x(min(e, w.upperBound)) - max(0, x(m.time))), height: H * 0.45)
                            .offset(x: max(0, x(m.time)), y: H * 0.3)
                    } else if w.contains(m.time) {
                        Rectangle().fill(color(m.category)).frame(width: 2, height: H * 0.7).offset(x: x(m.time) - 1, y: H * 0.15)
                    }
                }
                if let i = inPoint, w.contains(i) {
                    Rectangle().fill(Color.white.opacity(0.18)).frame(width: max(1, abs(x(time) - x(i))), height: H)
                        .offset(x: min(x(i), x(time)))
                }
                if w.contains(time) {
                    Rectangle().fill(Color.white).frame(width: 2, height: H).offset(x: x(time) - 1)
                }
                HStack {
                    Text(ClipMath.clock(w.lowerBound)); Spacer(); Text(ClipMath.clock(w.upperBound))
                }
                .font(.system(size: 9, design: .monospaced)).foregroundColor(.secondary)
                .padding(.horizontal, 4).offset(y: H - 12)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                guard duration > 0 else { return }
                seek(w.lowerBound + Double(min(max(0, v.location.x), W) / W) * (w.upperBound - w.lowerBound))
            })
        }
    }
}

/// Clip Studio's own plain keys while its window is key (not while typing in a field). They are listed in
/// ShortcutManager.windowKeys, so user shortcuts never fire here (a "1" can't cut input 1 to Program from this window).
private struct ClipKeys: NSViewRepresentable {
    let handle: (NSEvent) -> Bool
    func makeNSView(context: Context) -> KeyView { let v = KeyView(); v.handle = handle; return v }
    func updateNSView(_ v: KeyView, context: Context) { v.handle = handle }

    final class KeyView: NSView {
        var handle: ((NSEvent) -> Bool)?
        private var monitor: Any?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let m = monitor { NSEvent.removeMonitor(m) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] ev in
                guard let self, let w = self.window, ev.window === w, w.isKeyWindow else { return ev }
                if w.firstResponder is NSText { return ev }
                if !ev.modifierFlags.intersection([.command, .control, .option]).isEmpty { return ev }
                return self.handle?(ev) == true ? nil : ev
            }
        }
        deinit { if let m = monitor { NSEvent.removeMonitor(m) } }
    }
}
