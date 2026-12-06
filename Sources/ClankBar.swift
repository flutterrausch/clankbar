// ClankBar: menu bar app showing the 5-hour and weekly limits of whatever
// account the Claude desktop app is signed into. Reads the app's claude.ai cookies
// (decrypted with the "Claude Safe Storage" Keychain item) on every refresh, so it
// follows account switches. Visuals follow CodexBar: two stacked "remaining" bars.

import AppKit
import Network
import ServiceManagement
import SwiftUI

// MARK: - State

@MainActor
final class UsageModel: ObservableObject {
    @Published var snapshot: Snapshot?
    @Published var error: String?
    @Published var notice: String?
    @Published var others = AccountStore.others(than: nil)
    @Published var loading = false
    /// The Claude Code CLI's account while it's a different one than the desktop app's and its
    /// numbers are current; shown live instead of "Last seen".
    @Published var cliEmail: String?
    private var lastCLICheck = Date.distantPast
    /// The time every relative text is computed against. Ticked by the app delegate, because
    /// SwiftUI skips redrawing views whose limits haven't changed, which froze their countdowns.
    @Published var now = Date()
    var onChange: (() -> Void)?
    private var retries = 0

    func refresh() {
        guard !loading else { return }
        loading = true
        Task {
            do {
                let s = try await ClaudeAPI.fetch()
                snapshot = s
                now = s.updated
                if s.email != ClaudeAPI.unknownEmail { AccountStore.save(s) }
                error = nil
                notice = nil
                retries = 0
            } catch where Self.isOffline(error) {
                // Typically right after boot or wake, before Wi-Fi is up. The path monitor
                // refreshes as soon as the network is back.
                notice = "Waiting for a network connection…"
                retries = 0
            } catch {
                // While the desktop app switches accounts its cookies are briefly stale or
                // half-written. Retry quietly a few times before calling it an error.
                if Self.isTransient(error), retries < 6 {
                    retries += 1
                    notice = "Waiting for Claude desktop to finish switching accounts…"
                    DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.refresh() }
                } else {
                    self.error = error.localizedDescription
                    notice = nil
                    retries = 0
                }
            }
            await refreshCLI()
            others = AccountStore.others(than: snapshot?.email)
            loading = false
            onChange?()
        }
    }

    /// At most every 90 s: menu opens and the desktop retries shouldn't add calls to this endpoint.
    private func refreshCLI() async {
        guard Date().timeIntervalSince(lastCLICheck) >= 90 else { return }
        lastCLICheck = Date()
        guard let s = await ClaudeCode.fetch() else { cliEmail = nil; return }
        let isDesktop = s.email.lowercased() == snapshot?.email.lowercased()
        if !isDesktop { AccountStore.save(s) }
        cliEmail = isDesktop ? nil : s.email
    }

    func isLive(_ s: Snapshot) -> Bool {
        s.email == cliEmail && now.timeIntervalSince(s.updated) < 300
    }

    private let pathMonitor = NWPathMonitor()

    func startNetworkMonitor() {
        pathMonitor.pathUpdateHandler = { path in
            guard path.status == .satisfied else { return }
            Task { @MainActor [weak self] in
                guard let self, self.snapshot == nil || self.error != nil || self.notice != nil else { return }
                self.refresh()
            }
        }
        pathMonitor.start(queue: .main)
    }

    static func isOffline(_ error: Error) -> Bool {
        guard let e = error as? URLError else { return false }
        return [.notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
                .dnsLookupFailed, .timedOut, .dataNotAllowed, .internationalRoamingOff].contains(e.code)
    }

    static func isTransient(_ error: Error) -> Bool {
        switch error as? FetchError {
        case .http(let code): code == 401 || code == 403
        case .notSignedIn: true
        default: false
        }
    }
}

// MARK: - Menu bar icon

func statusIcon(session: Double?, weekly: Double?) -> NSImage {
    let img = NSImage(size: NSSize(width: 19, height: 15), flipped: true) { _ in
        for (y, left) in [(1.5, session), (8.5, weekly)] {
            let track = NSRect(x: 0.5, y: y, width: 18, height: 5)
            NSColor.black.withAlphaComponent(0.3).setFill()
            NSBezierPath(roundedRect: track, xRadius: 1.5, yRadius: 1.5).fill()
            if let left, left > 0 {
                var fill = track
                fill.size.width = max(3, 18 * left / 100)
                NSColor.black.setFill()
                NSBezierPath(roundedRect: fill, xRadius: 1.5, yRadius: 1.5).fill()
            }
        }
        return true
    }
    img.isTemplate = true
    return img
}

// MARK: - Popover UI

/// Bar gradients by severity: green while you're fine, through amber, to red when far behind or nearly out.
let gradientStops: [(UInt32, UInt32)] = [
    (0x9BEA5A, 0x22C98A),  // lime → emerald
    (0xF7D154, 0xF5A524),  // yellow → amber
    (0xFF8A5C, 0xFF3D6E),  // coral → raspberry
]

func gradient(severity: Double) -> [Color] {
    let x = min(1, max(0, severity)) * Double(gradientStops.count - 1)
    let i = min(Int(x), gradientStops.count - 2), t = x - Double(i)
    // Blend in hue, the short way round, so in-between colors stay clean instead of going olive.
    let hsb = { (v: UInt32) -> (h: CGFloat, s: CGFloat, b: CGFloat) in
        let c = { (shift: UInt32) in CGFloat(v >> shift & 0xFF) / 255 }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0
        NSColor(srgbRed: c(16), green: c(8), blue: c(0), alpha: 1).getHue(&h, saturation: &s, brightness: &b, alpha: nil)
        return (h, s, b)
    }
    let mix = { (a: UInt32, b: UInt32) -> Color in
        let (p, q) = (hsb(a), hsb(b))
        var dh = q.h - p.h
        if dh > 0.5 { dh -= 1 } else if dh < -0.5 { dh += 1 }
        let h = (p.h + dh * t + 1).truncatingRemainder(dividingBy: 1)
        return Color(hue: h, saturation: p.s + (q.s - p.s) * t, brightness: p.b + (q.b - p.b) * t)
    }
    return [mix(gradientStops[i].0, gradientStops[i + 1].0), mix(gradientStops[i].1, gradientStops[i + 1].1)]
}

/// Fills with what's left, like the menu bar icon, so it shrinks as you use the limit.
struct UsageBar: View {
    let severity: Double
    let left: Double
    /// What would be left if you'd spent evenly so far. Fill ending left of it means you're behind pace.
    let expectedLeft: Double?

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.2))
                Capsule()
                    .fill(LinearGradient(colors: gradient(severity: severity),
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(left > 0 ? 6 : 0, g.size.width * left / 100))
                if let expectedLeft {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.primary.opacity(0.6))
                        .frame(width: 2, height: g.size.height + 4)
                        .offset(x: g.size.width * expectedLeft / 100 - 1)
                }
            }
        }
        .frame(height: 6)
    }
}

struct LimitView: View {
    let limit: Limit
    let now: Date
    /// Off for an account whose numbers aren't current: they can't say when it runs out.
    var showsRunsOut = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(limit.label).font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(limit.wasResetAt == nil ? "\(Int(limit.left.rounded()))% left" : "Unknown")
                    .font(.system(size: 12)).monospacedDigit()
            }
            let severity = limit.severity(at: now)
            UsageBar(severity: severity, left: limit.wasResetAt == nil ? limit.left : 0,
                     expectedLeft: limit.expected(at: now).map { 100 - $0 })
            HStack {
                if let r = limit.resetsAt { Text("Reset \(relative(r, now: now))") }
                else if let r = limit.wasResetAt { Text("Reset at \(clock(r, now: now)), not checked since") }
                else { Text("Not started yet") }
                Spacer()
                if let p = limit.paceText(at: now) {
                    Text(p).foregroundStyle(limit.inDeficit(at: now) && severity >= 0.5 ? Color.orange : Color.secondary)
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            if showsRunsOut, let r = limit.runsOut(at: now) {
                Text(r).font(.system(size: 11)).foregroundStyle(severity >= 0.5 ? Color.orange : Color.secondary)
            }
        }
    }
}

/// "Name · email" on one line, the name in medium weight; when it doesn't fit,
/// the middle is cut at its measured width.
struct AccountLabel: View {
    let name: String?
    let email: String

    var body: some View {
        Label {
            (name.map { Text($0).fontWeight(.medium) + Text(" · ") } ?? Text("")) + Text(email)
        } icon: {
            Image(systemName: "person.crop.circle")
        }
        .font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
    }

    /// Width the label needs to fit untruncated: icon, spacing and the text measured in its fonts.
    var idealWidth: CGFloat {
        let medium = NSFont.systemFont(ofSize: 12, weight: .medium), regular = NSFont.systemFont(ofSize: 12)
        let text = (name ?? "").size(withAttributes: [.font: medium]).width
            + ((name.map { _ in " · " } ?? "") + email).size(withAttributes: [.font: regular]).width
        return 22 + ceil(text)
    }
}

/// "Last seen 19:59" next to an account that isn't active.
func lastSeen(_ date: Date, now: Date) -> String { "Last seen \(clock(date, now: now))" }

/// "Updated just now" / "Updated 3m ago".
func updatedText(_ date: Date, now: Date) -> String {
    let s = Int(now.timeIntervalSince(date))
    return s < 60 ? "Updated just now" : "Updated \(s / 60)m ago"
}

/// Next to the Claude Code CLI's account while its numbers are current.
func cliText(_ date: Date, now: Date) -> String { "Claude Code · \(updatedText(date, now: now))" }

/// An account that isn't active in the desktop app: same layout, dimmed. Its last-seen numbers,
/// or current ones while it's the Claude Code CLI's account (`live`).
struct OtherAccountView: View {
    let snapshot: Snapshot
    let account: AccountLabel
    let live: Bool
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                account
                Spacer(minLength: 8)
                Text(live ? cliText(snapshot.updated, now: now) : lastSeen(snapshot.updated, now: now))
                    .font(.system(size: 11)).fixedSize()
            }
            .foregroundStyle(.secondary)
            ForEach(snapshot.limits.map { $0.aged(at: now) }) { l in
                LimitView(limit: l, now: now, showsRunsOut: live)
            }
        }
        .opacity(live ? 0.8 : 0.55)
    }
}

struct PopoverView: View {
    @ObservedObject var model: UsageModel
    @AppStorage("refreshOnOpen") private var refreshOnOpen = true
    /// Display-only stand-ins for screenshots; stored accounts keep their real emails.
    @AppStorage("fakeEmails") private var fakeEmails = false
    static let fakes = [("Alex", "alex.morgan@example.com"), ("Alex", "alex@studio.example.org"),
                        ("Sam", "sam.taylor@example.net"), ("Jo", "jo.becker@example.com")]

    /// Name (as the desktop app shows it in its lower-left corner) and email.
    func account(_ s: Snapshot, fake i: Int) -> AccountLabel {
        let fake = Self.fakes[i % Self.fakes.count]
        return fakeEmails ? AccountLabel(name: fake.0, email: fake.1) : AccountLabel(name: s.name, email: s.email)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("ClankBar for Claude").font(.system(size: 15, weight: .bold)).padding(.bottom, 8)
            HStack(alignment: .firstTextBaseline) {
                if let s = model.snapshot {
                    account(s, fake: 0)
                }
                Spacer(minLength: 8)
                if model.loading { ProgressView().controlSize(.small) }
                else if let s = model.snapshot {
                    Text(updatedText(s.updated, now: model.now)).font(.system(size: 11)).fixedSize()
                }
            }
            .foregroundStyle(.secondary)
            if let n = model.notice {
                Label(n, systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if let e = model.error {
                Label(e, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if let s = model.snapshot {
                ForEach(s.limits) { l in
                    LimitView(limit: l, now: model.now)
                }
            } else if model.error == nil {
                Text("Loading…").foregroundStyle(.secondary)
            }
            ForEach(Array(model.others.enumerated()), id: \.element.email) { i, o in
                Divider()
                OtherAccountView(snapshot: o, account: account(o, fake: i + 1), live: model.isLive(o), now: model.now)
            }
            Divider()
            VStack(alignment: .leading, spacing: 2) {
                MenuRow(title: "Refresh", icon: "arrow.clockwise") { model.refresh() }
                MenuRow(title: "Usage Dashboard", icon: "chart.bar") {
                    NSWorkspace.shared.open(URL(string: "https://claude.ai/settings/usage")!)
                }
                CheckRow(title: "Launch at Login", isOn: launchAtLogin)
                CheckRow(title: "Refresh on Open", isOn: $refreshOnOpen)
                CheckRow(title: "Fake Accounts (for Screenshots)", isOn: $fakeEmails)
                MenuRow(title: "Quit", icon: "power") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: width)
    }

    /// Wide enough for every account line to fit, within 300...420; longer emails get cut in the middle.
    /// Only changes when an account or name first shows up, not as the "Updated" time ticks.
    var width: CGFloat {
        let small = { (s: String) in ceil(s.size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)]).width) }
        var lines: [CGFloat] = []
        if let s = model.snapshot {
            lines.append(account(s, fake: 0).idealWidth + max(small("Updated just now"), small("Updated 99m ago")))
        }
        for (i, o) in model.others.enumerated() {
            // A live row is under 5 minutes old, so "Updated just now" is its longest text.
            lines.append(account(o, fake: i + 1).idealWidth
                         + small(model.isLive(o) ? cliText(model.now, now: model.now) : lastSeen(o.updated, now: model.now)))
        }
        return min(420, max(300, (lines.max() ?? 0) + 8 + 2 * 14))
    }

    // Reads the real status each time, so a failed register shows as unchecked.
    // (Not @State: with the Command Line Tools and newer SDKs that's a macro whose plugin only ships with Xcode.)
    var launchAtLogin: Binding<Bool> {
        Binding(get: { SMAppService.mainApp.status == .enabled }, set: { on in
            try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
            model.objectWillChange.send()
        })
    }
}

/// A setting shown like a checked NSMenu item: a quiet checkmark instead of a checkbox.
struct CheckRow: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        MenuRow(title: title, icon: "checkmark", quietIcon: true, showsIcon: isOn) { isOn.toggle() }
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

struct MenuRow: View {
    let title: String
    let icon: String
    var quietIcon = false
    var showsIcon = true
    let action: () -> Void
    @StateObject private var hover = Hover()

    var body: some View {
        Button(action: action) {
            HStack {
                Image(systemName: icon).frame(width: 16).opacity(showsIcon ? 1 : 0)
                    .foregroundStyle(quietIcon ? .secondary : .primary)
                Text(title)
                Spacer()
            }
            .font(.system(size: 13))
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 5).fill(hover.on ? Color.secondary.opacity(0.15) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { hover.on = $0 }
    }
}

/// Hover flag for MenuRow (see launchAtLogin for why not @State).
final class Hover: ObservableObject { @Published var on = false }

// MARK: - App

/// Borderless dropdown panel. Positioned by hand below the menu bar instead of an
/// NSPopover, which anchors to the status button and lands on top of the menu bar
/// when a menu bar manager (Hidden Bar) has collapsed the icon.
final class DropdownPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = UsageModel()
    var item: NSStatusItem!
    var panel: DropdownPanel!
    var host: NSHostingView<PopoverView>!
    var timer: Timer?
    var clockTimer: Timer?
    var outsideClick: Any?
    var escapeKey: Any?

    func applicationDidFinishLaunching(_ note: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "ClankBar"  // keeps the position after you Cmd-drag the icon
        item.button?.image = statusIcon(session: nil, weekly: nil)
        item.button?.target = self
        item.button?.action = #selector(toggle)

        host = NSHostingView(rootView: PopoverView(model: model))
        host.translatesAutoresizingMaskIntoConstraints = false
        let fx = NSVisualEffectView()
        fx.material = .popover
        fx.state = .active
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 10
        fx.layer?.masksToBounds = true
        fx.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: fx.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: fx.trailingAnchor),
            host.topAnchor.constraint(equalTo: fx.topAnchor),
            host.bottomAnchor.constraint(equalTo: fx.bottomAnchor),
        ])
        panel = DropdownPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .transient]
        panel.contentView = fx

        model.onChange = { [weak self] in
            self?.updateIcon()
            if self?.panel.isVisible == true { self?.layoutPanel() }
        }
        model.refresh()
        model.startNetworkMonitor()
        // After sleep the numbers are stale; if the network isn't back yet, the monitor retries.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.model.refresh() }
        }
        if CommandLine.arguments.contains("--open") {  // for screenshots / testing
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.toggle() }
        }
        // claude.ai allows ~20-25 usage checks per 10 minutes per account; every 2 minutes is plenty.
        timer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.model.refresh() }
        }
        clockTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.panel.isVisible else { return }
                self.model.now = Date()
                self.layoutPanel()  // a line like "Runs out" can appear or disappear as time passes
            }
        }
    }

    func updateIcon() {
        let limits = model.snapshot?.limits ?? []
        let left = { (id: String) in limits.first { $0.id == id }?.left }
        item.button?.image = statusIcon(session: left("five_hour"), weekly: left("seven_day"))
        item.button?.toolTip = model.error ?? limits.prefix(2)
            .map { "\($0.label): \(Int($0.left.rounded()))% left" }.joined(separator: "\n")
    }

    /// Just below the menu bar, centered under the icon when it's on screen, else at the right edge.
    func layoutPanel() {
        let size = host.fittingSize
        let iconFrame = item.button?.window?.frame
        let screen = item.button?.window?.screen ?? NSScreen.main!
        let area = screen.visibleFrame
        var x = area.maxX - size.width - 8
        if let f = iconFrame, f.minX >= screen.frame.minX, f.maxX <= screen.frame.maxX {
            x = f.midX - size.width / 2
        }
        x = min(max(x, area.minX + 8), area.maxX - size.width - 8)
        panel.setFrame(NSRect(x: x, y: area.maxY - 4 - size.height, width: size.width, height: size.height), display: true)
    }

    @objc func toggle() {
        panel.isVisible ? close() : open()
    }

    func open() {
        if UserDefaults.standard.object(forKey: "refreshOnOpen") as? Bool ?? true { model.refresh() }
        model.now = Date()
        layoutPanel()
        panel.orderFrontRegardless()
        panel.makeKey()
        outsideClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in self?.close() }
        }
        escapeKey = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            if e.keyCode == 53 { self?.close(); return nil }
            return e
        }
    }

    func close() {
        panel.orderOut(nil)
        if let m = outsideClick { NSEvent.removeMonitor(m); outsideClick = nil }
        if let m = escapeKey { NSEvent.removeMonitor(m); escapeKey = nil }
    }
}

@main
enum Main {
    static func main() {
        let app = NSApplication.shared
        let delegate = MainActor.assumeIsolated { AppDelegate() }
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
