import AppKit
import CoreGraphics
import Foundation

final class EventGuard {
    static let syntheticMagicTag: Int64 = 0x5343_4744 // "SCGD"

    /// Default protected apps (Clip Studio Paint).
    static let defaultTargetBundleIDs: Set<String> = [
        "jp.co.celsys.CLIPSTUDIOPAINT",
        "jp.co.celsys.CLIPSTUDIOPAINT.EX",
        "jp.co.celsys.CLIPSTUDIOPAINT.PRO"
    ]

    var isEnabled: Bool = true {
        didSet {
            if !isEnabled {
                resetPendingState()
            }
            GuardLogger.shared.log("Auto-guard toggled: \(isEnabled ? "ON" : "OFF")")
            onStateChange?()
        }
    }

    var onlyTargetApps: Bool = true {
        didSet {
            GuardLogger.shared.log("Scope changed: \(onlyTargetApps ? "CSP only" : "All apps")")
            onStateChange?()
        }
    }

    private(set) var isRunning: Bool = false
    private(set) var rescueCount: Int = 0
    private(set) var lastRescueDescription: String?

    var onStateChange: (() -> Void)?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var watchdogTimer: Timer?

    // Protected by main thread (event tap is scheduled on main run loop).
    private var frontmostBundleID: String = ""
    private var isRightButtonPending: Bool = false
    private var rightDownUptime: TimeInterval = 0
    private var lastRightDragUptime: TimeInterval = 0
    private var rightDownLocation: CGPoint = .zero
    private var lastRescueUptime: TimeInterval = 0

    // Hotkey: Control + Option + Command + U (keyCode 32 = 'U')
    private let rescueHotkeyCode: Int64 = 32

    private var workspaceObserver: NSObjectProtocol?

    init() {
        frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self = self else { return }
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self.frontmostBundleID = app?.bundleIdentifier ?? ""
            // Clear pending state if user switched away from a non-target app
            if !self.shouldGuardCurrentApp() {
                self.resetPendingState()
            }
        }
    }

    deinit {
        stop()
        if let observer = workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    static func hasAccessibilityPermission(prompt: Bool = false) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    @discardableResult
    func start() -> Bool {
        if isRunning { return true }
        guard Self.hasAccessibilityPermission(prompt: false) else {
            GuardLogger.shared.log("Cannot start EventGuard: Accessibility permission not granted.")
            return false
        }

        let mask: CGEventMask =
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.rightMouseUp.rawValue) |
            (1 << CGEventType.rightMouseDragged.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.leftMouseDragged.rawValue) |
            (1 << CGEventType.mouseMoved.rawValue) |
            (1 << CGEventType.keyDown.rawValue)

        let refcon = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo -> Unmanaged<CGEvent>? in
                guard let userInfo = userInfo else {
                    return Unmanaged.passUnretained(event)
                }
                let instance = Unmanaged<EventGuard>.fromOpaque(userInfo).takeUnretainedValue()
                instance.handleEvent(type: type, event: event)
                return Unmanaged.passUnretained(event)
            },
            userInfo: refcon
        ) else {
            GuardLogger.shared.log("Failed to create CGEventTap.")
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        self.eventTap = tap
        self.runLoopSource = source
        self.isRunning = true

        startWatchdog()
        GuardLogger.shared.log("EventGuard started successfully.")
        onStateChange?()
        return true
    }

    func stop() {
        watchdogTimer?.invalidate()
        watchdogTimer = nil

        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
        isRunning = false
        resetPendingState()
        onStateChange?()
    }

    /// Manual emergency rescue: sends Escape (to exit any stuck menu loop) + RightMouseUp.
    func triggerManualRescue() {
        GuardLogger.shared.log("Manual rescue triggered (frontmost: \(frontmostBundleID)).")
        resetPendingState()
        postEscapeKey()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.postSyntheticRightMouseUp(reason: "手动快捷键/菜单解锁")
        }
    }

    // MARK: - Event Handling

    private func shouldGuardCurrentApp() -> Bool {
        if !onlyTargetApps { return true }
        return Self.defaultTargetBundleIDs.contains(frontmostBundleID)
    }

    private func resetPendingState() {
        isRightButtonPending = false
        rightDownUptime = 0
        lastRightDragUptime = 0
    }

    private func handleEvent(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
                GuardLogger.shared.log("EventTap re-enabled after system disable (\(type.rawValue)).")
            }
            return
        }

        // Ignore our own synthetic events.
        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticMagicTag {
            return
        }

        // Global manual rescue hotkey: Control + Option + Command + U
        if type == .keyDown {
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            let flags = event.flags
            let required: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
            if keyCode == rescueHotkeyCode && flags.contains(required) {
                DispatchQueue.main.async { [weak self] in
                    self?.triggerManualRescue()
                }
            }
            return
        }

        guard isEnabled, shouldGuardCurrentApp() else { return }

        let now = ProcessInfo.processInfo.systemUptime

        switch type {
        case .rightMouseDown:
            isRightButtonPending = true
            rightDownUptime = now
            lastRightDragUptime = now
            rightDownLocation = event.location

        case .rightMouseDragged:
            if isRightButtonPending {
                lastRightDragUptime = now
                rightDownLocation = event.location
            }

        case .rightMouseUp:
            resetPendingState()

        case .leftMouseDown, .leftMouseDragged:
            // User started drawing/clicking with Apple Pencil or mouse while a RightMouseDown
            // never received its matching RightMouseUp.
            if isRightButtonPending && (now - rightDownUptime) >= 0.06 {
                let physicalRightDown = CGEventSource.buttonState(.hidSystemState, button: .right)
                if !physicalRightDown {
                    resetPendingState()
                    DispatchQueue.main.async { [weak self] in
                        self?.postSyntheticRightMouseUp(reason: "检测到落笔/左键但右键未松开")
                    }
                }
            }

        case .mouseMoved:
            // macOS only emits mouseMoved when no mouse button is held; if right button were
            // genuinely held, macOS emits rightMouseDragged instead.
            if isRightButtonPending && (now - rightDownUptime) >= 0.15 {
                let physicalRightDown = CGEventSource.buttonState(.hidSystemState, button: .right)
                if !physicalRightDown {
                    resetPendingState()
                    DispatchQueue.main.async { [weak self] in
                        self?.postSyntheticRightMouseUp(reason: "检测到指针移动但右键未松开")
                    }
                }
            }

        default:
            break
        }
    }

    private func startWatchdog() {
        watchdogTimer?.invalidate()
        watchdogTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self = self, self.isEnabled, self.isRightButtonPending else { return }
            let now = ProcessInfo.processInfo.systemUptime
            // If no rightMouseDragged for > 2.0s and physical HID right button is not held,
            // assume Sidecar dropped the RightMouseUp event.
            let idleSinceDrag = now - self.lastRightDragUptime
            let physicalRightDown = CGEventSource.buttonState(.hidSystemState, button: .right)
            if idleSinceDrag >= 2.0 && !physicalRightDown {
                self.resetPendingState()
                self.postSyntheticRightMouseUp(reason: "超时自动释放丢失的右键")
            }
        }
    }

    // MARK: - Synthetic Event Injection

    private func postEscapeKey() {
        let escKeyCode: CGKeyCode = 53
        let src = CGEventSource(stateID: .hidSystemState)
        if let down = CGEvent(keyboardEventSource: src, virtualKey: escKeyCode, keyDown: true),
           let up = CGEvent(keyboardEventSource: src, virtualKey: escKeyCode, keyDown: false) {
            down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticMagicTag)
            up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticMagicTag)
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
    }

    private func postSyntheticRightMouseUp(reason: String) {
        let now = ProcessInfo.processInfo.systemUptime
        // Debounce to avoid double-firing within 150ms.
        if (now - lastRescueUptime) < 0.15 { return }
        lastRescueUptime = now

        let currentLocation = CGEvent(source: nil)?.location ?? rightDownLocation
        let src = CGEventSource(stateID: .hidSystemState)

        guard let upEvent = CGEvent(
            mouseEventSource: src,
            mouseType: .rightMouseUp,
            mouseCursorPosition: currentLocation,
            mouseButton: .right
        ) else {
            GuardLogger.shared.log("Failed to construct synthetic RightMouseUp event.")
            return
        }

        upEvent.setIntegerValueField(.eventSourceUserData, value: Self.syntheticMagicTag)
        upEvent.post(tap: .cghidEventTap)

        rescueCount += 1
        let timeStr = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        lastRescueDescription = "\(timeStr) · \(reason)"
        GuardLogger.shared.log("Posted synthetic RightMouseUp (#\(rescueCount)): \(reason)")
        onStateChange?()
    }
}
