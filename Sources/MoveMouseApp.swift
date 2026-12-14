import AppKit
import ApplicationServices
import Combine
import IOKit.pwr_mgt
import SwiftUI

// MARK: - Movement Style

enum MovementStyle: String, CaseIterable, Identifiable {
    case subtle = "Subtle (1 px)"
    case circle = "Small Circle"
    case randomHop = "Gentle Hop"

    var id: String { rawValue }

    var description: String {
        switch self {
        case .subtle: return "Nudges 1 px and back — nearly invisible."
        case .circle: return "Traces a small smooth circle."
        case .randomHop: return "Moves 12–28 px in a random direction."
        }
    }
}

// MARK: - Activity Log

struct ActivityLogEntry: Identifiable {
    let id = UUID()
    let timestamp: Date
    let message: String
    let icon: String
    let isHighlight: Bool
}

// MARK: - Engine

@MainActor
final class MoveMouseEngine: ObservableObject {
    @Published var isRunning: Bool = false {
        didSet {
            if isRunning {
                start()
            } else {
                stop()
            }
        }
    }

    @Published var intervalSeconds: Int {
        didSet {
            UserDefaults.standard.set(intervalSeconds, forKey: "intervalSeconds")
            secondsRemaining = intervalSeconds
        }
    }

    @Published var style: MovementStyle {
        didSet {
            UserDefaults.standard.set(style.rawValue, forKey: "movementStyle")
        }
    }

    @Published var preventSleep: Bool {
        didSet {
            UserDefaults.standard.set(preventSleep, forKey: "preventSleep")
            updateSleepAssertion()
        }
    }

    @Published var onlyWhenIdle: Bool {
        didSet {
            UserDefaults.standard.set(onlyWhenIdle, forKey: "onlyWhenIdle")
        }
    }

    @Published var startAtLaunch: Bool {
        didSet {
            UserDefaults.standard.set(startAtLaunch, forKey: "startAtLaunch")
        }
    }

    @Published private(set) var secondsRemaining: Int = 30
    @Published private(set) var moveCount: Int = 0
    @Published private(set) var lastMovedAt: Date?
    @Published private(set) var isAccessibilityTrusted: Bool = AXIsProcessTrusted()
    @Published private(set) var logs: [ActivityLogEntry] = []
    @Published private(set) var movePulse: Bool = false

    private var timer: Timer?
    private var sleepAssertionID: IOPMAssertionID = 0
    private var hasSleepAssertion = false
    private var circleStep: Int = 0
    private var lastSimulatedMoveTime: Date = .distantPast
    private var wasUserActive: Bool = false

    var progress: Double {
        guard intervalSeconds > 0 else { return 0 }
        return Double(secondsRemaining) / Double(intervalSeconds)
    }

    var onStateChange: (() -> Void)?

    init() {
        let savedInterval = UserDefaults.standard.integer(forKey: "intervalSeconds")
        self.intervalSeconds = savedInterval > 0 ? savedInterval : 30

        if let savedStyle = UserDefaults.standard.string(forKey: "movementStyle"),
           let parsed = MovementStyle(rawValue: savedStyle) {
            self.style = parsed
        } else {
            self.style = .subtle
        }

        if UserDefaults.standard.object(forKey: "preventSleep") != nil {
            self.preventSleep = UserDefaults.standard.bool(forKey: "preventSleep")
        } else {
            self.preventSleep = true
        }

        if UserDefaults.standard.object(forKey: "onlyWhenIdle") != nil {
            self.onlyWhenIdle = UserDefaults.standard.bool(forKey: "onlyWhenIdle")
        } else {
            self.onlyWhenIdle = true
        }

        self.startAtLaunch = UserDefaults.standard.bool(forKey: "startAtLaunch")
        self.secondsRemaining = self.intervalSeconds

        if self.startAtLaunch {
            self.isRunning = true
        }
    }

    func refreshAccessibilityStatus() {
        isAccessibilityTrusted = AXIsProcessTrusted()
    }

    func requestAccessibilityPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.refreshAccessibilityStatus()
        }
    }

    func triggerMoveNow() {
        performMouseMove()
        secondsRemaining = intervalSeconds
    }

    func clearLogs() {
        logs.removeAll()
    }

    private func appendLog(_ message: String, icon: String = "info.circle", isHighlight: Bool = false) {
        let entry = ActivityLogEntry(
            timestamp: Date(),
            message: message,
            icon: icon,
            isHighlight: isHighlight
        )
        logs.insert(entry, at: 0)
        if logs.count > 40 {
            logs.removeLast(logs.count - 40)
        }
    }

    private func start() {
        refreshAccessibilityStatus()
        secondsRemaining = intervalSeconds
        wasUserActive = false
        updateSleepAssertion()
        appendLog("Started (\(intervalSeconds)s · \(style.rawValue))", icon: "play.circle.fill")
        onStateChange?()

        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tick()
            }
        }
        if let timer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        wasUserActive = false
        releaseSleepAssertion()
        appendLog("Paused", icon: "pause.circle")
        onStateChange?()
    }

    private func tick() {
        refreshAccessibilityStatus()

        if onlyWhenIdle {
            let idleSeconds = systemIdleSeconds()
            // Ignore our own simulated move from the last 1.5 seconds.
            let sinceSimulated = Date().timeIntervalSince(lastSimulatedMoveTime)
            if sinceSimulated > 1.5 && idleSeconds < 1.5 {
                if !wasUserActive {
                    wasUserActive = true
                    appendLog("User active · timer reset", icon: "hand.raised")
                }
                secondsRemaining = intervalSeconds
                return
            }
        }

        wasUserActive = false
        if secondsRemaining > 1 {
            secondsRemaining -= 1
        } else {
            performMouseMove()
            secondsRemaining = intervalSeconds
        }
    }

    private func systemIdleSeconds() -> CFTimeInterval {
        let mouseIdle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .mouseMoved)
        let keyIdle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        let clickIdle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown)
        return min(mouseIdle, min(keyIdle, clickIdle))
    }

    private func performMouseMove() {
        guard let currentPos = CGEvent(source: nil)?.location else { return }
        lastSimulatedMoveTime = Date()

        switch style {
        case .subtle:
            let nudged = clampToDisplays(CGPoint(x: currentPos.x + 1, y: currentPos.y))
            postMove(to: nudged)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.postMove(to: currentPos)
            }

        case .circle:
            let radius: CGFloat = 14
            let steps = 12
            let angle = (Double(circleStep) / Double(steps)) * 2.0 * .pi
            circleStep = (circleStep + 1) % steps
            let next = clampToDisplays(
                CGPoint(
                    x: currentPos.x + CGFloat(cos(angle)) * radius,
                    y: currentPos.y + CGFloat(sin(angle)) * radius
                )
            )
            postMove(to: next)

        case .randomHop:
            let distance = CGFloat.random(in: 12...28)
            let angle = CGFloat.random(in: 0..<(2 * .pi))
            let next = clampToDisplays(
                CGPoint(
                    x: currentPos.x + cos(angle) * distance,
                    y: currentPos.y + sin(angle) * distance
                )
            )
            postMove(to: next)
        }

        moveCount += 1
        lastMovedAt = Date()
        appendLog("Moved cursor · \(style.rawValue)", icon: "cursorarrow.motionlines", isHighlight: true)

        withAnimation(.spring(response: 0.3, dampingFraction: 0.5)) {
            movePulse = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            withAnimation(.easeOut(duration: 0.25)) {
                self?.movePulse = false
            }
        }
    }

    private func postMove(to point: CGPoint) {
        if let moveEvent = CGEvent(
            mouseEventSource: nil,
            mouseType: .mouseMoved,
            mouseCursorPosition: point,
            mouseButton: .left
        ) {
            moveEvent.post(tap: .cghidEventTap)
        }
        // Also warp cursor so movement is visible even without HID event tap permission.
        CGWarpMouseCursorPosition(point)
    }

    private func clampToDisplays(_ point: CGPoint) -> CGPoint {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return point }

        // Convert primary screen top-left origin to NSScreen coordinates if needed,
        // or clamp to the union of CGDisplay bounds.
        var minX = CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude

        for screen in screens {
            if let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID {
                let bounds = CGDisplayBounds(displayID)
                minX = min(minX, bounds.minX)
                minY = min(minY, bounds.minY)
                maxX = max(maxX, bounds.maxX - 1)
                maxY = max(maxY, bounds.maxY - 1)
            }
        }

        guard minX <= maxX, minY <= maxY else { return point }
        return CGPoint(
            x: min(max(point.x, minX), maxX),
            y: min(max(point.y, minY), maxY)
        )
    }

    private func updateSleepAssertion() {
        if isRunning && preventSleep {
            if !hasSleepAssertion {
                let reason = "MoveMouse is keeping the Mac awake" as CFString
                let result = IOPMAssertionCreateWithName(
                    kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                    IOPMAssertionLevel(kIOPMAssertionLevelOn),
                    reason,
                    &sleepAssertionID
                )
                hasSleepAssertion = (result == kIOReturnSuccess)
            }
        } else {
            releaseSleepAssertion()
        }
    }

    private func releaseSleepAssertion() {
        if hasSleepAssertion {
            IOPMAssertionRelease(sleepAssertionID)
            hasSleepAssertion = false
            sleepAssertionID = 0
        }
    }
}

// MARK: - SwiftUI Popover View

struct PopoverView: View {
    @ObservedObject var engine: MoveMouseEngine
    let onQuit: () -> Void

    private let intervals: [(label: String, seconds: Int)] = [
        ("10s", 10),
        ("30s", 30),
        ("1m", 60),
        ("2m", 120),
        ("5m", 300)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header with animated countdown ring
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .stroke(Color.secondary.opacity(0.2), lineWidth: 3.5)

                    Circle()
                        .trim(from: 0, to: engine.isRunning ? engine.progress : 0)
                        .stroke(
                            engine.isRunning ? Color.green : Color.secondary.opacity(0.4),
                            style: StrokeStyle(lineWidth: 3.5, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                        .animation(.easeInOut(duration: 0.45), value: engine.secondsRemaining)
                        .animation(.easeInOut(duration: 0.25), value: engine.isRunning)

                    if engine.movePulse {
                        Circle()
                            .stroke(Color.green.opacity(0.45), lineWidth: 2)
                            .scaleEffect(1.35)
                            .opacity(0)
                            .animation(.easeOut(duration: 0.45), value: engine.movePulse)
                    }

                    Image(systemName: engine.isRunning ? "cursorarrow.motionlines" : "cursorarrow")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(engine.isRunning ? .green : .secondary)
                        .scaleEffect(engine.movePulse ? 1.25 : 1.0)
                }
                .frame(width: 36, height: 36)

                VStack(alignment: .leading, spacing: 2) {
                    Text("MoveMouse")
                        .font(.headline)
                    Text(engine.isRunning
                         ? "Active · next move in \(engine.secondsRemaining)s"
                         : "Paused")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .contentTransition(.numericText())
                        .animation(.easeInOut(duration: 0.2), value: engine.secondsRemaining)
                }

                Spacer(minLength: 8)

                Button {
                    engine.isRunning.toggle()
                } label: {
                    Text(engine.isRunning ? "Pause" : "Start")
                        .frame(minWidth: 58)
                }
                .buttonStyle(.borderedProminent)
                .tint(engine.isRunning ? .orange : .accentColor)
                .controlSize(.regular)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
            }

            if !engine.isAccessibilityTrusted {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                    Text("Accessibility permission lets macOS reset idle timers reliably.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Allow") {
                        engine.requestAccessibilityPermission()
                    }
                    .controlSize(.mini)
                }
                .padding(8)
                .background(Color.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            Divider()

            // Interval
            VStack(alignment: .leading, spacing: 6) {
                Text("Interval")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Picker("Interval", selection: $engine.intervalSeconds) {
                    ForEach(intervals, id: \.seconds) { item in
                        Text(item.label).tag(item.seconds)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            // Style
            VStack(alignment: .leading, spacing: 6) {
                Text("Movement Style")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Picker("Style", selection: $engine.style) {
                    ForEach(MovementStyle.allCases) { style in
                        Text(style.rawValue).tag(style)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()

                Text(engine.style.description)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Divider()

            // Options
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Prevent display sleep", isOn: $engine.preventSleep)
                    .toggleStyle(.switch)
                    .controlSize(.small)

                Toggle("Pause while typing or moving mouse", isOn: $engine.onlyWhenIdle)
                    .toggleStyle(.switch)
                    .controlSize(.small)

                Toggle("Start moving automatically on app launch", isOn: $engine.startAtLaunch)
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            .font(.subheadline)

            Divider()

            // Activity Log
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Activity Log")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Spacer()

                    if !engine.logs.isEmpty {
                        Button("Clear") {
                            engine.clearLogs()
                        }
                        .font(.caption2)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    }
                }

                if engine.logs.isEmpty {
                    Text("No activity yet — click Start to begin.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 6)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 5) {
                            ForEach(engine.logs) { entry in
                                HStack(spacing: 6) {
                                    Image(systemName: entry.icon)
                                        .font(.system(size: 10))
                                        .foregroundStyle(entry.isHighlight ? .green : .secondary)
                                        .frame(width: 14)

                                    Text(entry.message)
                                        .font(.caption2)
                                        .lineLimit(1)
                                        .foregroundStyle(entry.isHighlight ? .primary : .secondary)

                                    Spacer()

                                    Text(entry.timestamp.formatted(date: .omitted, time: .standard))
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                        .monospacedDigit()
                                }
                                .transition(.opacity.combined(with: .move(edge: .top)))
                            }
                        }
                        .animation(.easeOut(duration: 0.2), value: engine.logs.count)
                    }
                    .frame(height: 74)
                }
            }

            Divider()

            // Footer
            HStack {
                if let last = engine.lastMovedAt {
                    Text("Moves: \(engine.moveCount) · Last: \(last.formatted(date: .omitted, time: .shortened))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                } else {
                    Text("Moves: 0")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button("Move Now") {
                    engine.triggerMoveNow()
                }
                .controlSize(.small)

                Button("Quit") {
                    onQuit()
                }
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 336)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - AppDelegate & Entry Point

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private let engine = MoveMouseEngine()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.action = #selector(togglePopover(_:))
            button.target = self
        }
        self.statusItem = item

        let pop = NSPopover()
        pop.behavior = .transient
        let hosting = NSHostingController(
            rootView: PopoverView(engine: engine) {
                NSApplication.shared.terminate(nil)
            }
        )
        hosting.sizingOptions = .preferredContentSize
        pop.contentViewController = hosting
        hosting.view.layoutSubtreeIfNeeded()
        pop.contentSize = hosting.view.fittingSize
        self.popover = pop

        engine.onStateChange = { [weak self] in
            self?.updateStatusIcon()
        }
        updateStatusIcon()
    }

    private func updateStatusIcon() {
        guard let button = statusItem?.button else { return }
        let symbolName = engine.isRunning ? "cursorarrow.motionlines" : "cursorarrow"
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "MoveMouse")
        image?.isTemplate = true
        button.image = image
        button.toolTip = engine.isRunning ? "MoveMouse (Active)" : "MoveMouse (Paused)"
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem?.button, let popover else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            engine.refreshAccessibilityStatus()
            if let hosting = popover.contentViewController {
                hosting.view.layoutSubtreeIfNeeded()
                let fitting = hosting.view.fittingSize
                if fitting.width > 0 && fitting.height > 0 {
                    popover.contentSize = fitting
                }
            }
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

@main
enum MoveMouseMain {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}

