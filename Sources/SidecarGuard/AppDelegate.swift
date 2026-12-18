import AppKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let eventGuard = EventGuard()
    private var permissionPollTimer: Timer?

    private let statusMenuItem = NSMenuItem(title: "状态：初始化中…", action: nil, keyEquivalent: "")
    private let statsMenuItem = NSMenuItem(title: "已自动解锁：0 次", action: nil, keyEquivalent: "")
    private let lastRescueMenuItem = NSMenuItem(title: "最近记录：无", action: nil, keyEquivalent: "")
    private let autoGuardMenuItem = NSMenuItem(title: "启用自动防假死修复", action: #selector(toggleAutoGuard), keyEquivalent: "")
    private let scopeMenuItem = NSMenuItem(title: "仅对 CLIP STUDIO PAINT 生效", action: #selector(toggleScope), keyEquivalent: "")
    private let launchAtLoginMenuItem = NSMenuItem(title: "开机自动启动", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
    private let permissionMenuItem = NSMenuItem(title: "授予「辅助功能」权限…", action: #selector(openAccessibilitySettings), keyEquivalent: "")

    private enum PrefKey {
        static let autoGuardEnabled = "autoGuardEnabled"
        static let onlyTargetApps = "onlyTargetApps"
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        loadPreferences()
        setupStatusItem()

        eventGuard.onStateChange = { [weak self] in
            DispatchQueue.main.async {
                self?.refreshMenuUI()
            }
        }

        if EventGuard.hasAccessibilityPermission(prompt: true) {
            eventGuard.start()
        } else {
            startPermissionPolling()
        }

        refreshMenuUI()
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionPollTimer?.invalidate()
        eventGuard.stop()
    }

    // MARK: - Setup

    private func loadPreferences() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: PrefKey.autoGuardEnabled) != nil {
            eventGuard.isEnabled = defaults.bool(forKey: PrefKey.autoGuardEnabled)
        }
        if defaults.object(forKey: PrefKey.onlyTargetApps) != nil {
            eventGuard.onlyTargetApps = defaults.bool(forKey: PrefKey.onlyTargetApps)
        }
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        updateStatusIcon()

        let menu = NSMenu()
        statusMenuItem.isEnabled = false
        statsMenuItem.isEnabled = false
        lastRescueMenuItem.isEnabled = false

        menu.addItem(statusMenuItem)
        menu.addItem(statsMenuItem)
        menu.addItem(lastRescueMenuItem)
        menu.addItem(.separator())

        let manualItem = NSMenuItem(
            title: "立即手动解锁 (⌃⌥⌘U)",
            action: #selector(triggerManualRescue),
            keyEquivalent: ""
        )
        manualItem.target = self
        menu.addItem(manualItem)
        menu.addItem(.separator())

        autoGuardMenuItem.target = self
        scopeMenuItem.target = self
        launchAtLoginMenuItem.target = self
        menu.addItem(autoGuardMenuItem)
        menu.addItem(scopeMenuItem)
        menu.addItem(launchAtLoginMenuItem)
        menu.addItem(.separator())

        permissionMenuItem.target = self
        menu.addItem(permissionMenuItem)

        let openLogItem = NSMenuItem(title: "查看运行日志…", action: #selector(openLogFile), keyEquivalent: "")
        openLogItem.target = self
        menu.addItem(openLogItem)
        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 SidecarGuard", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    private func updateStatusIcon() {
        guard let button = statusItem.button else { return }
        let symbolName: String
        if !eventGuard.isRunning {
            symbolName = "exclamationmark.shield"
        } else if eventGuard.isEnabled {
            symbolName = "checkmark.shield"
        } else {
            symbolName = "shield.slash"
        }

        if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "SidecarGuard") {
            image.isTemplate = true
            button.image = image
        } else {
            button.title = "SG"
        }
    }

    private func refreshMenuUI() {
        updateStatusIcon()

        let hasPerm = EventGuard.hasAccessibilityPermission(prompt: false)
        if !hasPerm {
            statusMenuItem.title = "状态：等待授予「辅助功能」权限"
            permissionMenuItem.isHidden = false
        } else if !eventGuard.isRunning {
            statusMenuItem.title = "状态：未启动（请重试授权）"
            permissionMenuItem.isHidden = false
        } else if eventGuard.isEnabled {
            let scopeText = eventGuard.onlyTargetApps ? "CLIP STUDIO PAINT" : "所有应用"
            statusMenuItem.title = "状态：运行中 · 保护 \(scopeText)"
            permissionMenuItem.isHidden = true
        } else {
            statusMenuItem.title = "状态：已暂停"
            permissionMenuItem.isHidden = true
        }

        statsMenuItem.title = "已自动解锁：\(eventGuard.rescueCount) 次"
        if let desc = eventGuard.lastRescueDescription {
            lastRescueMenuItem.title = "最近：\(desc)"
            lastRescueMenuItem.isHidden = false
        } else {
            lastRescueMenuItem.isHidden = true
        }

        autoGuardMenuItem.state = eventGuard.isEnabled ? .on : .off
        scopeMenuItem.state = eventGuard.onlyTargetApps ? .on : .off
        launchAtLoginMenuItem.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
    }

    private func startPermissionPolling() {
        permissionPollTimer?.invalidate()
        permissionPollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] timer in
            guard let self = self else {
                timer.invalidate()
                return
            }
            if EventGuard.hasAccessibilityPermission(prompt: false) {
                timer.invalidate()
                self.permissionPollTimer = nil
                self.eventGuard.start()
                self.refreshMenuUI()
            }
        }
    }

    // MARK: - Actions

    @objc private func triggerManualRescue() {
        eventGuard.triggerManualRescue()
    }

    @objc private func toggleAutoGuard() {
        eventGuard.isEnabled.toggle()
        UserDefaults.standard.set(eventGuard.isEnabled, forKey: PrefKey.autoGuardEnabled)
        refreshMenuUI()
    }

    @objc private func toggleScope() {
        eventGuard.onlyTargetApps.toggle()
        UserDefaults.standard.set(eventGuard.onlyTargetApps, forKey: PrefKey.onlyTargetApps)
        refreshMenuUI()
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
                GuardLogger.shared.log("Launch at login disabled.")
            } else {
                try SMAppService.mainApp.register()
                GuardLogger.shared.log("Launch at login enabled.")
            }
        } catch {
            GuardLogger.shared.log("Failed to toggle launch at login: \(error.localizedDescription)")
        }
        refreshMenuUI()
    }

    @objc private func openAccessibilitySettings() {
        _ = EventGuard.hasAccessibilityPermission(prompt: true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        startPermissionPolling()
    }

    @objc private func openLogFile() {
        let url = GuardLogger.shared.logFileURL
        if !FileManager.default.fileExists(atPath: url.path) {
            GuardLogger.shared.log("Log opened by user.")
        }
        NSWorkspace.shared.open(url)
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
