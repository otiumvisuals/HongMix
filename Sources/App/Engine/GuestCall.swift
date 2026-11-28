import Foundation

/// Guest Call: guests call in through VDO.Ninja (window "Video Call", inputs of kind Video Call).
/// HongMix keeps the room's director page open in a hidden embedded browser (not an input: no tile, not
/// saved, not mixed) and drives it with VDO.Ninja's own `processMessage()`; once a second it reads the guest
/// list from the page. Each Video Call input is a browser input that shows one guest's clean view link.
/// The logic (links, guest list, commands) is GuestCallLogic.swift. Main thread.
final class GuestCallEngine: ObservableObject {
    static let shared = GuestCallEngine()

    /// The project's room (saved with the project); nil until a call is set up.
    @Published private(set) var room: GuestRoom?
    @Published private(set) var call = GuestCall()
    /// The director page is open (call started).
    @Published private(set) var active = false
    /// The director page answers (VDO.Ninja loaded and joined).
    @Published private(set) var connected = false

    /// The switcher's inputs (set by SwitcherEngine): the Video Call inputs are found among them.
    var inputs: () -> [InputSource] = { [] }

    /// What a Video Call input shows with no guest on it.
    static let blankPage = "data:text/html,<html><body style='margin:0;background:black'></body></html>"

    private var director: BrowserInput?
    private var timer: Timer?
    private var pollSent: Date?     // a poll whose answer hasn't come (lost when the page wasn't ready yet)

    private init() {
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
    }

    // MARK: Room and call

    /// Opening a project: its room (the call itself stays off until started).
    func load(_ r: GuestRoom?) {
        stop()
        room = r
        call = GuestCall()
        syncInputs()
    }

    func newRoom() {
        let was = active
        stop()
        room = GuestRoom.make()
        if was { start() }
    }

    func setServer(_ s: String) {
        guard var r = room, r.server != s else { return }
        r.server = s
        let was = active
        stop()
        room = r
        if was { start() }
    }

    /// Open the director page: guests can now be admitted.
    func start() {
        if room == nil { room = GuestRoom.make() }
        guard let r = room, director == nil else { return }
        var c = InputConfig(kind: .browser, name: "Video Call director")
        c.browserURL = r.directorURL.absoluteString
        c.browserWidth = 1280
        c.browserHeight = 720
        let d = BrowserInput(config: c)
        d.start()
        director = d
        active = true
    }

    /// Close the director page and take every guest off the inputs.
    func stop() {
        director?.stop()
        director = nil
        active = false
        connected = false
        call = GuestCall()
        syncInputs()
    }

    // MARK: Actions (window, API)

    func admit(_ sid: String) { send(.admit(sid)) }
    func mute(_ sid: String, _ on: Bool) { send(.mute(sid, on)) }
    func hangUp(_ sid: String) {
        call.unassign(sid)
        syncInputs()
        send(.hangUp(sid))
    }
    func chat(_ text: String, to sid: String?) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        send(.chat(t, to: sid))
        call.sent(t, to: sid)
    }
    /// A message that stays on the guest's screen (to everyone: one per guest).
    func pinned(_ text: String, to sid: String?) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        for g in call.guests where sid == nil || g.streamID == sid { send(.pinned(t, to: g.streamID)) }
        call.sent("📌 " + t, to: sid)
    }
    func setReady(_ sid: String, _ on: Bool) { call.setReady(sid, on) }

    /// Put a guest on Video Call input `slot` (0 = off the inputs).
    func assign(_ sid: String, slot: Int) {
        if slot <= 0 { call.unassign(sid) } else { call.assign(sid, slot: slot) }
        syncInputs()
    }

    /// Slot numbers of the Video Call inputs in the project.
    var slots: [Int] { Array(Set(inputs().filter { $0.config.kind == .videoCall }.map(\.config.guestSlot))).sorted() }

    /// The guest on a Video Call input (tile lamp, API).
    func guest(onInput i: InputSource) -> CallGuest? {
        guard i.config.kind == .videoCall, let sid = call.streamID(onSlot: i.config.guestSlot) else { return nil }
        return call.guest(sid)
    }

    private func send(_ c: GuestCommand) {
        let js = c.js
        if !js.isEmpty { director?.runJS(js) }
    }

    // MARK: API (GuestCall… functions)

    /// A guest by stream ID, name (case-insensitive) or position in the list (1-based).
    func find(_ key: String) -> CallGuest? {
        let k = key.trimmingCharacters(in: .whitespaces)
        if let g = call.guest(k) { return g }
        if let g = call.guests.first(where: { $0.label.caseInsensitiveCompare(k) == .orderedSame }) { return g }
        if let n = Int(k), call.guests.indices.contains(n - 1) { return call.guests[n - 1] }
        return nil
    }

    func api(_ fn: String, _ value: String) -> String? {
        guard Thread.isMainThread else { return DispatchQueue.main.sync { api(fn, value) } }
        // "guest,rest" values
        let parts = value.split(separator: ",", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespaces) }
        let rest = parts.count > 1 ? parts[1] : ""
        func guestArg() -> CallGuest? { parts.first.flatMap(find) }
        switch fn {
        case "guestcallstart": start()
        case "guestcallstop": stop()
        case "guestcalladmit":                 // Value = guest
            guard let g = guestArg() else { return "Guest not found: \(value)" }
            admit(g.streamID)
        case "guestcallassign":                // Value = guest,slot (0 = off the inputs)
            guard let g = guestArg(), let s = Int(rest) else { return "Value=guest,slot" }
            assign(g.streamID, slot: s)
        case "guestcallready", "guestcallnotready":    // Value = guest
            guard let g = guestArg() else { return "Guest not found: \(value)" }
            setReady(g.streamID, fn == "guestcallready")
        case "guestcallmute", "guestcallunmute":       // Value = guest
            guard let g = guestArg() else { return "Guest not found: \(value)" }
            mute(g.streamID, fn == "guestcallmute")
        case "guestcallhangup":                // Value = guest
            guard let g = guestArg() else { return "Guest not found: \(value)" }
            hangUp(g.streamID)
        case "guestcallchat", "guestcallpin":  // Value = text (everyone) or guest,text
            if let g = guestArg(), !rest.isEmpty {
                fn == "guestcallpin" ? pinned(rest, to: g.streamID) : chat(rest, to: g.streamID)
            } else {
                fn == "guestcallpin" ? pinned(value, to: nil) : chat(value, to: nil)
            }
        default: return "Unknown function"
        }
        return nil
    }

    // MARK: Director page

    /// Installs the chat hook once, then returns the guests (slimmed) and the chats since the last poll.
    private static let pollJS = """
    (function(){
      if (typeof getDetailedState !== 'function') return '';
      if (!window.__hmChat) {
        window.__hmChat = [];
        var orig = window.pokeAPI;
        window.pokeAPI = function(a, d, s) {
          if (a === 'chat' && d) window.__hmChat.push(d);
          if (orig) { try { return orig.apply(this, arguments); } catch (e) {} }
        };
      }
      var out = {}, all = {};
      try { all = getDetailedState() || {}; } catch (e) {}
      for (var k in all) {
        var x = all[k] || {}, o = x.others || {};
        out[k] = {streamID: x.streamID, label: x.label, director: !!x.director, muted: !!x.muted || String(o['mute-guest']) === '1',   // own mute or muted by a director
                  
                  others: {'remove-queue': o['remove-queue'] === true, 'hand-raised': o['hand-raised'] === true}};
      }
      var c = window.__hmChat; window.__hmChat = [];
      return JSON.stringify({d: out, c: c});
    })()
    """

    private func tick() {
        guard let d = director else { return }
        if let t = pollSent, Date().timeIntervalSince(t) < 3 { return }
        pollSent = Date()
        d.evalJS(Self.pollJS) { [weak self] text in
            DispatchQueue.main.async {
                guard let self else { return }
                self.pollSent = nil
                guard self.director === d else { return }
                self.read(text)
            }
        }
    }

    private func read(_ text: String) {
        guard let data = text.data(using: .utf8),
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            if connected { connected = false }
            return
        }
        if !connected { connected = true }
        var next = call
        if let list = o["d"], let ld = try? JSONSerialization.data(withJSONObject: list) { next.update(details: ld) }
        for c in o["c"] as? [Any] ?? [] {
            if let cd = try? JSONSerialization.data(withJSONObject: c) { next.received(chat: cd) }
        }
        if next.guests != call.guests || next.messages != call.messages { call = next }
        syncInputs()
    }

    /// Each Video Call input shows the guest on its slot, or black.
    private func syncInputs() {
        for i in inputs() where i.config.kind == .videoCall {
            guard let b = i as? BrowserInput else { continue }
            var page = Self.blankPage
            if active, let r = room, let sid = call.streamID(onSlot: i.config.guestSlot) {
                page = r.viewURL(streamID: sid).absoluteString
            }
            // running: navigate; not started yet: it opens config.browserURL
            if b.config.browserURL != page {
                b.navigate(page)
                b.config.browserURL = page
            }
        }
    }
}

