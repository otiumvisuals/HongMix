import SwiftUI
import AppKit

/// Main window, bottom row: inputs | module columns | audio mixer, with draggable dividers between them.
/// Widths come from BottomRowWidths (ModuleLayout.swift): the inputs take the rest, then the modules shrink,
/// then the mixer, then the row scrolls sideways.
struct BottomRow: View {
    @Environment(SwitcherEngine.self) var engine
    @Environment(\.openWindow) private var openWindow
    @Binding var sheet: SheetRequest?
    @Binding var audioInputStripsCollapsed: Bool
    let mixerVisible: Bool
    /// The mixer's automatic width (just wide enough for its strips) and its minimum.
    let autoMixerWidth: CGFloat
    let inputDockLeft: Bool
    @ViewState private var dragStart: Double? = nil

    /// Inputs never get narrower than about two tiles (plus the category bar).
    static let inputsMin = 380.0
    static let dockedInputs = 290.0

    private var mixerMin: Double { audioInputStripsCollapsed ? 250 : 340 }

    var body: some View {
        GeometryReader { geo in
            let total = Double(geo.size.width)
            let layout = engine.bottomLayout
            let maxSide = max(mixerMin, total * 0.6)
            let mixerWant = min(maxSide, max(mixerMin, layout.mixerWidth ?? Double(autoMixerWidth)))
            let w = BottomRowWidths.solve(total: total, inputsMin: inputDockLeft ? Self.dockedInputs : Self.inputsMin,
                                          modules: layout.modules.map { (min($0.width, maxSide), $0.kind.minWidth) },
                                          mixer: mixerVisible ? (mixerWant, mixerMin) : nil,
                                          inputsFixed: inputDockLeft ? Self.dockedInputs : nil)
            let row = HStack(spacing: 0) {
                InputGrid(sheet: $sheet)
                    .frame(width: CGFloat(w.inputs))
                    .frame(maxHeight: .infinity, alignment: .topLeading)
                if inputDockLeft { Spacer(minLength: 0) }
                ForEach(Array(layout.modules.enumerated()), id: \.element.id) { i, m in
                    ColumnDivider(help: L("드래그해서 모듈 너비 조절 · 더블클릭 = 기본 너비")) { dx in
                        if dragStart == nil { dragStart = w.modules[i] }
                        setWidth(m.id, (dragStart ?? m.width) - dx, max: maxSide)
                    } ended: { dragStart = nil } reset: { setWidth(m.id, m.kind.defaultWidth, max: maxSide) }
                    ModuleColumn(module: m, index: i, count: layout.modules.count)
                        .frame(width: CGFloat(w.modules[i]))
                }
                if mixerVisible {
                    ColumnDivider(help: L("드래그해서 오디오 믹서 너비 조절 · 더블클릭 = 자동")) { dx in
                        if dragStart == nil { dragStart = w.mixer }
                        engine.bottomLayout.mixerWidth = min(maxSide, max(mixerMin, (dragStart ?? w.mixer) - dx))
                    } ended: { dragStart = nil } reset: { engine.bottomLayout.mixerWidth = nil }
                    AudioMixerPanel(sheet: $sheet, inputStripsCollapsed: $audioInputStripsCollapsed,
                                    onPopOut: { openWindow(id: "audiomixer") })
                        .frame(width: CGFloat(w.mixer))
                        .frame(maxHeight: .infinity)
                }
            }
            if w.contentWidth > total + 0.5 {
                ScrollView(.horizontal) { row.frame(width: CGFloat(w.contentWidth), height: geo.size.height) }
            } else {
                row.frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .clipped()
    }

    private func setWidth(_ id: UUID, _ v: Double, max: Double) {
        guard let i = engine.bottomLayout.modules.firstIndex(where: { $0.id == id }) else { return }
        let m = engine.bottomLayout.modules[i]
        engine.bottomLayout.modules[i].width = Swift.min(max, Swift.max(m.kind.minWidth, v))
    }
}

/// A 7-point wide divider between columns: drag sideways, double-click to reset.
struct ColumnDivider: View {
    let help: String
    let changed: (Double) -> Void
    let ended: () -> Void
    let reset: () -> Void
    @ViewState private var lastClick = Date.distantPast

    var body: some View {
        ZStack {
            Rectangle().fill(Color.black).frame(width: 1)
            Capsule().fill(Color.white.opacity(0.18)).frame(width: 3, height: 40)
        }
        .frame(width: CGFloat(BottomRowWidths.divider))
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
        // one gesture: a drag resizes, two short clicks within 0.35 s reset (a separate double-tap gesture
        // held the drag back until it gave up)
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { g in if abs(g.translation.width) >= 1 { changed(Double(g.translation.width)) } }
            .onEnded { g in
                ended()
                guard abs(g.translation.width) < 2 else { return }
                let now = Date()
                if now.timeIntervalSince(lastClick) < 0.35 { reset(); lastClick = .distantPast } else { lastClick = now }
            })
        .help(help)
    }
}

/// One module column: a header (name, move, open as window, close) and the module's controls.
struct ModuleColumn: View {
    @Environment(SwitcherEngine.self) var engine
    @Environment(\.openWindow) private var openWindow
    let module: ModuleConfig
    let index: Int
    let count: Int

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: module.kind.symbol).font(.system(size: 10, weight: .semibold)).foregroundColor(.secondary)
                Text(module.kind.title).font(.system(size: 10, weight: .bold)).foregroundColor(.secondary).lineLimit(1)
                Spacer(minLength: 4)
                Menu {
                    Button(L("왼쪽으로")) { engine.bottomLayout.move(module.id, by: -1) }.disabled(index == 0)
                    Button(L("오른쪽으로")) { engine.bottomLayout.move(module.id, by: 1) }.disabled(index == count - 1)
                    Divider()
                    Button(L("창으로 열기")) { openWindowForModule() }
                    Button(L("모듈 닫기")) { engine.bottomLayout.remove(module.id) }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 11))
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help(L("모듈 메뉴"))
                Button { openWindowForModule() } label: {
                    Image(systemName: "macwindow").font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.borderless)
                .help(L("창으로 열기 (설정 · 편집)"))
                Button { engine.bottomLayout.remove(module.id) } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                }
                .buttonStyle(.borderless)
                .help(L("모듈 닫기"))
            }
            .padding(.horizontal, 8).frame(height: 26)
            Divider().overlay(Color.black.opacity(0.35))
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background(Color.black.opacity(0.12))
    }

    @ViewBuilder private var content: some View {
        switch module.kind {
        case .videoCue: VideoCueModule()
        default:
            Text(L("곧 제공됩니다")).font(.caption).foregroundColor(.secondary).padding()
        }
    }

    private func openWindowForModule() {
        switch module.kind {
        case .videoCue: openWindow(id: "videocue")
        case .talentCue: openWindow(id: "talentcue")
        case .replay: openWindow(id: "replay")
        case .ptz: openWindow(id: "ptz")
        case .scoreboard: break
        }
    }
}

/// "+ Module" items: the input row's header and View › Modules.
struct ModuleMenuItems: View {
    let engine: SwitcherEngine

    var body: some View {
        ForEach(ModuleKind.allCases.filter(\.available)) { k in
            Button {
                engine.bottomLayout.add(k)
            } label: {
                Label(k.title, systemImage: k.symbol)
            }
            .disabled(!engine.bottomLayout.canAdd(k))
        }
        Divider()
        Button(L("이 배치를 새 프로젝트의 기본으로")) { engine.bottomLayout.saveAsDefault() }
        Button(L("오디오 믹서 너비 자동")) { engine.bottomLayout.mixerWidth = nil }
            .disabled(engine.bottomLayout.mixerWidth == nil)
    }
}

// MARK: - Video Cue module

/// Compact Video Cue control: playlist tabs, now / remaining / next, big cue rows with play-pause, GO, ◀ ▶, STOP.
/// Adding, grouping, reordering and settings stay in the Video Cue window (nothing moves by accident live).
struct VideoCueModule: View {
    @ObservedObject private var cue = VideoCueEngine.shared

    var body: some View {
        VStack(spacing: 6) {
            if cue.allLists.count > 1 { tabs }
            nowNext
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(Array(cue.list.cues.enumerated()), id: \.element.id) { i, c in
                            if let g = groupStart(i) { groupHeader(g) }
                            row(i, c).id(c.id)
                        }
                    }
                    .padding(.horizontal, 6)
                }
                .onChange(of: cue.selected) { _, s in
                    if cue.list.cues.indices.contains(s) { withAnimation { proxy.scrollTo(cue.list.cues[s].id, anchor: .center) } }
                }
            }
            keys
        }
        .padding(.vertical, 6)
    }

    private var tabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(0..<cue.allLists.count, id: \.self) { k in
                    Button { cue.showList(k) } label: {
                        Text(cue.listName(k)).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                            .padding(.horizontal, 8).frame(height: 22)
                            .replayKey(k == cue.shown ? Theme.accent : ReplayKey.neutral, radius: 4)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 6)
        }
    }

    private var nowNext: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(cue.liveCue?.displayName ?? "—").font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 4)
                TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                    Text(cue.remaining.map { "−" + VideoCueWindow.clock($0) } ?? VideoCueWindow.clock(0))
                        .font(.system(size: 22, weight: .bold, design: .monospaced))
                        .foregroundColor(cue.remaining.map { $0 < 10 ? Theme.live : .white } ?? Color.white.opacity(0.18))
                }
            }
            HStack(spacing: 6) {
                Text(L("다음")).textCase(.uppercase).font(.system(size: 9, weight: .bold)).foregroundColor(.secondary)
                Text(cue.list.cues.indices.contains(cue.selected) ? cue.list.cues[cue.selected].displayName : "—")
                    .font(.system(size: 11, weight: .semibold)).foregroundColor(Theme.preview).lineLimit(1)
            }
        }
        .padding(.horizontal, 8)
    }

    /// The group that starts at cue `i` (a header row above it).
    private func groupStart(_ i: Int) -> CueGroup? {
        guard let g = cue.list.cues[i].group, i == 0 || cue.list.cues[i - 1].group != g else { return nil }
        return cue.list.groups?.first { $0.id == g }
    }

    private func groupHeader(_ g: CueGroup) -> some View {
        HStack(spacing: 6) {
            Button { cue.goGroup(g.id) } label: {
                Image(systemName: "play.fill").font(.system(size: 9)).frame(width: 22, height: 18)
                    .replayKey(HexColor.parse(g.color).map { Color(red: $0.0, green: $0.1, blue: $0.2) } ?? ReplayKey.neutral, radius: 3)
            }
            .buttonStyle(.plain)
            .help(L("그룹 재생"))
            Text(g.name).font(.system(size: 11, weight: .bold)).lineLimit(1)
            Spacer()
        }
        .padding(.top, 4)
    }

    private func row(_ i: Int, _ c: VideoCue) -> some View {
        let live = cue.liveIndex == i
        let next = cue.selected == i
        let pausable = live && c.kind != .still && cue.liveRunning
        return HStack(spacing: 6) {
            Button {
                if pausable { cue.togglePause() } else { cue.select(i); cue.go() }
            } label: {
                Image(systemName: pausable ? (cue.livePaused ? "play.fill" : "pause.fill") : "play.fill")
                    .font(.system(size: 13)).foregroundColor(live ? .white : Theme.preview)
                    .frame(width: 34, height: 28)
                    .replayKey(live && cue.livePaused ? Theme.accent : ReplayKey.neutral, radius: 5)
            }
            .buttonStyle(.plain)
            CueThumbnail(path: c.path, height: 28)
            Text("\(i + 1)").font(.system(size: 11, weight: .bold).monospacedDigit()).foregroundColor(.secondary)
                .frame(width: 22, alignment: .trailing)
            Text(c.displayName).font(.system(size: 12, weight: live ? .bold : .regular)).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 4).padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 5).fill(live ? Theme.live.opacity(0.55) : (next ? Theme.preview.opacity(0.22) : Color.white.opacity(0.04))))
        .contentShape(Rectangle())
        .onTapGesture { cue.select(i) }
    }

    private var keys: some View {
        HStack(spacing: 6) {
            Button { cue.go() } label: {
                Text("GO").font(.system(size: 18, weight: .heavy)).foregroundColor(.white)
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .replayKey(Color(red: 0.16, green: 0.55, blue: 0.25), radius: 6)
            }
            .buttonStyle(.plain)
            .disabled(!cue.list.cues.indices.contains(cue.selected))
            small("chevron.up", L("이전 큐 선택")) { cue.previous() }
            small("chevron.down", L("다음 큐 선택")) { cue.next() }
            Button { cue.stop() } label: {
                Text("STOP").font(.system(size: 12, weight: .heavy)).foregroundColor(.white)
                    .frame(width: 54, height: 36).replayKey(ReplayKey.neutral, radius: 6)
            }
            .buttonStyle(.plain)
            .help(L("현재 큐를 페이드아웃"))
        }
        .padding(.horizontal, 6)
    }

    private func small(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .bold)).foregroundColor(.white)
                .frame(width: 34, height: 36).replayKey(ReplayKey.neutral, radius: 6)
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
