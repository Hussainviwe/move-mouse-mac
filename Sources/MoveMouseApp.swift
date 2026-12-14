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

    private var timer: Timer?
    private var sleepAssertionID: IOPMAssertionID = 0
    private var hasSleepAssertion = false
    private var circleStep: Int = 0
    private var lastSimulatedMoveTime: Date = .distantPast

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

    private func start() {
        refreshAccessibilityStatus()
        secondsRemaining = intervalSeconds
        updateSleepAssertion()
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
        releaseSleepAssertion()
        onStateChange?()
    }

    private func tick() {
        refreshAccessibilityStatus()

        if onlyWhenIdle {
            let idleSeconds = systemIdleSeconds()
            // Ignore our own simulated move from the last 1.5 seconds.
            let sinceSimulated = Date().timeIntervalSince(lastSimulatedMoveTime)
            if sinceSimulated > 1.5 && idleSeconds < 1.5 {
                secondsRemaining = intervalSeconds
                return
            }
        }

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
        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack(spacing: 10) {
                Circle()
                    .fill(engine.isRunning ? Color.green : Color.secondary.opacity(0.5))
                    .frame(width: 10, height: 10)

                VStack(alignment: .leading, spacing: 1) {
                    Text("MoveMouse")
                        .font(.headline)
                    Text(engine.isRunning
                         ? "Active · next move in \(engine.secondsRemaining)s"
                         : "Paused")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                Spacer()

                Button {
                    engine.isRunning.toggle()
                } label: {
                    Text(engine.isRunning ? "Pause" : "Start")
                        .frame(minWidth: 58)
                }
                .buttonStyle(.borderedProminent)
                .tint(engine.isRunning ? .orange : .accentColor)
                .controlSize(.regular)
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
        .padding(16)
        .frame(width: 310)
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
        pop.contentViewController = NSHostingController(
            rootView: PopoverView(engine: engine) {
                NSApplication.shared.terminate(nil)
            }
        )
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

