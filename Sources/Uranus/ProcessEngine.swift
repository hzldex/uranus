import Foundation
import AppKit
import ApplicationServices
import Darwin
import ServiceManagement
import UniformTypeIdentifiers

@MainActor
final class UranusController: ObservableObject {
    @Published var config: UranusConfig
    @Published var states: [String: AgentRuntimeState] = [:]
    @Published var telemetry: VircsTelemetry = VircsTelemetry()
    @Published var activeAlert: UranusAlert? = nil
    @Published var isLoginItemEnabled: Bool = false
    @Published var now: Date = Date()
    @Published var isClaudeChromeRunning: Bool = false
    @Published var isClaudeChromeLaunching: Bool = false
    @Published var statusToast: String? = nil
    @Published var claudeResetTargetDate: Date? = nil
    @Published var claudeResetRawInput: String = ""

    /// Invoked after an agent finishes launching or focusing so the panel can gently dismiss.
    var onShouldDismissPanel: (() -> Void)?
    /// Notifies StatusBarController while an NSOpenPanel is presented so the popover stays pinned.
    var onModalPickerActiveChanged: ((Bool) -> Void)?

    private var workspaceObservers: [NSObjectProtocol] = []
    private var panelRefreshTimer: Timer?
    private var activeLaunchTasks: [String: Task<Void, Never>] = [:]
    private var claudeChromePid: pid_t? = nil
    private var cachedAppVersions: [String: String] = [:]
    private var toastClearTask: Task<Void, Never>?

    var runningCount: Int {
        config.agents.filter { states[$0.id]?.isRunning == true }.count
    }

    var isAnyAgentBusy: Bool {
        isClaudeChromeLaunching || states.values.contains { $0.phase.isBusy }
    }

    init() {
        UranusPaths.ensureDirectories()
        self.config = Self.loadOrCreateConfig()
        for agent in config.agents {
            states[agent.id] = AgentRuntimeState()
        }
        refreshLoginItemStatus()
        refreshRunningStates()
        refreshClaudeChromeState()
        loadSavedClaudeResetTime()
        setupWorkspaceObservers()
        refreshProxyPortQuick()
    }

    deinit {
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    // MARK: - Config Persistence

    private static func loadOrCreateConfig() -> UranusConfig {
        let url = UranusPaths.configFileURL
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(UranusConfig.self, from: data),
           !decoded.agents.isEmpty {
            return decoded
        }
        let defaults = UranusConfig.defaultConfig
        saveConfig(defaults)
        return defaults
    }

    private static func saveConfig(_ config: UranusConfig) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(config) {
            try? data.write(to: UranusPaths.configFileURL, options: .atomic)
        }
    }

    func reloadConfig() {
        let reloaded = Self.loadOrCreateConfig()
        self.config = reloaded
        for agent in reloaded.agents where states[agent.id] == nil {
            states[agent.id] = AgentRuntimeState()
        }
        refreshRunningStates()
        refreshProxyPortQuick()
        Haptics.align()
    }

    func openConfigInEditor() {
        UranusPaths.ensureDirectories()
        if !FileManager.default.fileExists(atPath: UranusPaths.configFileURL.path) {
            Self.saveConfig(config)
        }
        NSWorkspace.shared.open(UranusPaths.configFileURL)
    }

    func revealConfigInFinder() {
        UranusPaths.ensureDirectories()
        if !FileManager.default.fileExists(atPath: UranusPaths.configFileURL.path) {
            Self.saveConfig(config)
        }
        NSWorkspace.shared.activateFileViewerSelecting([UranusPaths.configFileURL])
    }

    func openLogsFolder() {
        UranusPaths.ensureDirectories()
        NSWorkspace.shared.open(UranusPaths.logsDir)
    }

    // MARK: - Live In-App Config Editing

    func saveCurrentConfig() {
        Self.saveConfig(config)
        for agent in config.agents where states[agent.id] == nil {
            states[agent.id] = AgentRuntimeState()
        }
        refreshRunningStates()
        refreshProxyPortQuick()
    }

    func upsertAgent(_ agent: AgentConfig) {
        if let idx = config.agents.firstIndex(where: { $0.id == agent.id }) {
            config.agents[idx] = agent
        } else {
            config.agents.append(agent)
            states[agent.id] = AgentRuntimeState()
        }
        saveCurrentConfig()
        Haptics.align()
    }

    func deleteAgent(id: String) {
        config.agents.removeAll { $0.id == id }
        states.removeValue(forKey: id)
        saveCurrentConfig()
        Haptics.tap()
    }

    func moveAgent(id: String, offset: Int) {
        guard let idx = config.agents.firstIndex(where: { $0.id == id }) else { return }
        let targetIdx = idx + offset
        guard targetIdx >= 0 && targetIdx < config.agents.count else { return }
        let item = config.agents.remove(at: idx)
        config.agents.insert(item, at: targetIdx)
        saveCurrentConfig()
        Haptics.align()
    }

    func updateVircsSettings(host: String, port: UInt16, syncScript: String, claudeChromeScript: String) {
        config.vircsProxyHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        config.vircsProxyPort = port
        config.vircsSyncScript = syncScript.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedChrome = claudeChromeScript.trimmingCharacters(in: .whitespacesAndNewlines)
        config.claudeChromeScript = trimmedChrome.isEmpty ? UranusConfig.defaultClaudeChromeScript : trimmedChrome
        saveCurrentConfig()
        Haptics.align()
    }

    func resetToDefaultConfig() {
        config = UranusConfig.defaultConfig
        states = [:]
        for agent in config.agents {
            states[agent.id] = AgentRuntimeState()
        }
        saveCurrentConfig()
        Haptics.level()
    }

    // MARK: - In-App Log Reader

    func readLog(for agentId: String) -> String {
        let url = UranusPaths.logFileURL(for: agentId)
        guard let text = try? String(contentsOf: url, encoding: .utf8), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ""
        }
        return text
    }

    func clearLog(for agentId: String) {
        let url = UranusPaths.logFileURL(for: agentId)
        try? "".write(to: url, atomically: true, encoding: .utf8)
        Haptics.align()
    }

    // MARK: - Native File Picker Helpers

    struct PickedTarget {
        let path: String
        let bundleId: String?
        let displayName: String?
    }

    func pickTarget(for launchType: AgentLaunchType, currentPath: String) -> PickedTarget? {
        onModalPickerActiveChanged?(true)
        defer { onModalPickerActiveChanged?(false) }

        let openPanel = NSOpenPanel()
        openPanel.canChooseFiles = true
        openPanel.canChooseDirectories = false
        openPanel.allowsMultipleSelection = false
        openPanel.treatsFilePackagesAsDirectories = false
        openPanel.showsHiddenFiles = (launchType == .script)

        if launchType == .app {
            openPanel.title = "选择 macOS 应用 (.app)"
            openPanel.prompt = "选择应用"
            openPanel.allowedContentTypes = [.applicationBundle]
            openPanel.directoryURL = URL(fileURLWithPath: "/Applications")
        } else {
            openPanel.title = "选择启动脚本 (.zsh / .sh)"
            openPanel.prompt = "选择脚本"
            let expanded = (currentPath as NSString).expandingTildeInPath
            let parent = URL(fileURLWithPath: expanded).deletingLastPathComponent()
            if FileManager.default.fileExists(atPath: parent.path) {
                openPanel.directoryURL = parent
            } else {
                openPanel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
            }
        }

        NSApp.activate()
        guard openPanel.runModal() == .OK, let url = openPanel.url else {
            return nil
        }

        if launchType == .app {
            let bundle = Bundle(url: url)
            let bid = bundle?.bundleIdentifier
            let name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? url.deletingPathExtension().lastPathComponent
            return PickedTarget(path: url.path, bundleId: bid, displayName: name)
        } else {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let displayPath = url.path.hasPrefix(home)
                ? "~" + url.path.dropFirst(home.count)
                : url.path
            return PickedTarget(path: displayPath, bundleId: nil, displayName: nil)
        }
    }

    // MARK: - Login Item

    func refreshLoginItemStatus() {
        if #available(macOS 13.0, *) {
            isLoginItemEnabled = (SMAppService.mainApp.status == .enabled)
        }
    }

    func toggleLoginItem() {
        guard #available(macOS 13.0, *) else { return }
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
            Haptics.align()
        } catch {
            activeAlert = UranusAlert(
                agentId: "uranus",
                agentName: "Uranus",
                summary: "无法切换开机自启：\(error.localizedDescription)",
                rawLog: String(describing: error),
                suggestsSyncConfig: false
            )
        }
        refreshLoginItemStatus()
    }

    // MARK: - Panel Visibility Lifecycle

    func panelDidOpen() {
        now = Date()
        refreshRunningStates()
        refreshClaudeChromeState()
        refreshProxyPortQuick()
        refreshLoginItemStatus()

        panelRefreshTimer?.invalidate()
        panelRefreshTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.now = Date()
                self.refreshRunningStates()
                self.refreshClaudeChromeState()
                self.refreshProxyPortQuick()
            }
        }
    }

    func panelDidClose() {
        panelRefreshTimer?.invalidate()
        panelRefreshTimer = nil
    }

    // MARK: - Workspace Monitoring

    private func setupWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter
        let launchObs = center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshRunningStates()
                self?.refreshClaudeChromeState()
            }
        }
        let terminateObs = center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshRunningStates()
                self?.refreshClaudeChromeState()
            }
        }
        workspaceObservers = [launchObs, terminateObs]
    }

    func refreshRunningStates() {
        let runningApps = NSWorkspace.shared.runningApplications
        for agent in config.agents {
            let matchedApp = runningApps.first { app in
                guard let bid = app.bundleIdentifier, !app.isTerminated else { return false }
                return agent.bundleIdentifiers.contains(bid)
            }
            var state = states[agent.id] ?? AgentRuntimeState()
            if let app = matchedApp {
                state.isRunning = true
                state.pid = app.processIdentifier
                state.startDate = Self.processStartDate(pid: app.processIdentifier) ?? state.startDate ?? Date()
                if state.appVersion == nil {
                    state.appVersion = resolveAppVersion(for: agent, runningApp: app)
                }
                if case .launching = state.phase {
                    state.phase = .idle
                } else if case .relaunching(let step) = state.phase, !step.contains("退出") && !step.contains("释放") {
                    state.phase = .idle
                }
            } else {
                state.isRunning = false
                state.pid = nil
                state.startDate = nil
                if state.appVersion == nil {
                    state.appVersion = resolveAppVersion(for: agent, runningApp: nil)
                }
                if case .stopping = state.phase {
                    state.phase = .idle
                }
            }
            states[agent.id] = state
        }
    }

    private func findRunningApplications(for agent: AgentConfig) -> [NSRunningApplication] {
        let matched = NSWorkspace.shared.runningApplications.filter { app in
            guard let bid = app.bundleIdentifier, !app.isTerminated else { return false }
            return agent.bundleIdentifiers.contains(bid)
        }
        // Prefer the main GUI process (.regular) over any background helper sharing the bundle ID.
        return matched.sorted { lhs, rhs in
            let lReg = (lhs.activationPolicy == .regular)
            let rReg = (rhs.activationPolicy == .regular)
            return lReg && !rReg
        }
    }

    private static func processStartDate(pid: pid_t) -> Date? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        let result = mib.withUnsafeMutableBufferPointer { buffer in
            sysctl(buffer.baseAddress, 4, &info, &size, nil, 0)
        }
        guard result == 0, size > 0 else { return nil }
        let tv = info.kp_proc.p_starttime
        let seconds = TimeInterval(tv.tv_sec) + TimeInterval(tv.tv_usec) / 1_000_000.0
        return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
    }

    // MARK: - Unified Agent Actions

    /// Primary click action: focuses app if already running, otherwise launches via script or native app.
    func trigger(agent: AgentConfig) {
        let currentState = states[agent.id] ?? AgentRuntimeState()
        guard !currentState.phase.isBusy else { return }

        if currentState.isRunning {
            focus(agent: agent)
        } else {
            launch(agent: agent, isRelaunch: false)
        }
    }

    func focus(agent: AgentConfig) {
        let apps = findRunningApplications(for: agent)
        guard let target = apps.first else {
            refreshRunningStates()
            launch(agent: agent, isRelaunch: false)
            return
        }
        Haptics.align()
        bringApplicationToFront(target)
    }

    private func bringApplicationToFront(_ target: NSRunningApplication, allowOpenReopen: Bool = true) {
        if target.isHidden {
            target.unhide()
        }
        if #available(macOS 14.0, *) {
            NSApp.yieldActivation(to: target)
        }
        _ = target.activate(options: [.activateAllWindows])

        // On macOS 14+, cooperative activation from a non-activating status bar panel can be ignored
        // or fail to switch Spaces / unminimize windows. Sending a LaunchServices reopen on the already-running
        // bundle reliably switches Spaces, unminimizes, and raises the existing instance without spawning a new one.
        if allowOpenReopen, let bundleURL = target.bundleURL {
            let openConfig = NSWorkspace.OpenConfiguration()
            openConfig.activates = true
            openConfig.createsNewApplicationInstance = false
            NSWorkspace.shared.openApplication(at: bundleURL, configuration: openConfig) { _, _ in }
        }
    }

    func launchAllStopped() {
        Haptics.tap()
        let stopped = config.agents.filter { !(states[$0.id]?.isRunning ?? false) && !(states[$0.id]?.phase.isBusy ?? false) }
        for agent in stopped {
            launch(agent: agent, isRelaunch: false, dismissOnSuccess: false)
        }
    }

    func quitAllRunning() {
        Haptics.tap()
        for agent in config.agents where states[agent.id]?.isRunning == true {
            quit(agent: agent)
        }
    }

    func quit(agent: AgentConfig) {
        let apps = findRunningApplications(for: agent)
        guard !apps.isEmpty else {
            refreshRunningStates()
            return
        }
        Haptics.tap()
        var state = states[agent.id] ?? AgentRuntimeState()
        state.phase = .stopping
        states[agent.id] = state

        for app in apps {
            app.terminate()
        }

        Task { [weak self] in
            for _ in 0..<25 {
                try? await Task.sleep(nanoseconds: 200_000_000)
                await MainActor.run {
                    self?.refreshRunningStates()
                }
                if await MainActor.run(body: { self?.states[agent.id]?.isRunning == false }) {
                    break
                }
            }
            await MainActor.run {
                if self?.states[agent.id]?.phase == .stopping {
                    self?.states[agent.id]?.phase = .idle
                }
            }
        }
    }

    func relaunch(agent: AgentConfig) {
        guard !(states[agent.id]?.phase.isBusy ?? false) else { return }
        Haptics.tap()
        activeAlert = nil

        activeLaunchTasks[agent.id]?.cancel()
        activeLaunchTasks[agent.id] = Task { [weak self] in
            guard let self else { return }
            self.setPhase(for: agent.id, phase: .relaunching(step: "正在优雅退出..."))

            let runningApps = self.findRunningApplications(for: agent)
            for app in runningApps {
                app.terminate()
            }

            // Wait cleanly until both NSWorkspace and optional pgrep pattern report exit
            var exited = false
            for attempt in 0..<40 {
                try? await Task.sleep(nanoseconds: 200_000_000)
                if Task.isCancelled { return }
                self.refreshRunningStates()
                let wsGone = self.findRunningApplications(for: agent).isEmpty
                let patternGone: Bool
                if let pattern = agent.processPattern {
                    patternGone = !(await Self.pgrepMatches(pattern: pattern))
                } else {
                    patternGone = true
                }
                if wsGone && patternGone {
                    exited = true
                    break
                }
                if attempt == 18 {
                    self.setPhase(for: agent.id, phase: .relaunching(step: "等待旧进程释放..."))
                }
            }

            if !exited {
                self.setPhase(for: agent.id, phase: .idle)
                self.activeAlert = UranusAlert(
                    agentId: agent.id,
                    agentName: agent.name,
                    summary: "旧进程尚未退出，请先在 \(agent.name) 中保存并按 Command-Q 退出后重试。",
                    rawLog: "Graceful termination timed out after 8s.",
                    suggestsSyncConfig: false
                )
                return
            }

            // Let Electron profile locks settle cleanly before relaunching
            try? await Task.sleep(nanoseconds: 350_000_000)
            if Task.isCancelled { return }
            self.launch(agent: agent, isRelaunch: true)
        }
    }

    private func launch(agent: AgentConfig, isRelaunch: Bool, dismissOnSuccess: Bool = true) {
        Haptics.tap()
        activeAlert = nil
        activeLaunchTasks[agent.id]?.cancel()

        switch agent.launchType {
        case .app:
            activeLaunchTasks[agent.id] = Task { [weak self] in
                await self?.launchNativeApp(agent: agent, isRelaunch: isRelaunch, dismissOnSuccess: dismissOnSuccess)
            }
        case .script:
            activeLaunchTasks[agent.id] = Task { [weak self] in
                await self?.launchScriptAgent(agent: agent, isRelaunch: isRelaunch, dismissOnSuccess: dismissOnSuccess)
            }
        }
    }

    private func launchNativeApp(agent: AgentConfig, isRelaunch: Bool, dismissOnSuccess: Bool) async {
        let appPath = agent.resolvedTargetPath
        guard FileManager.default.fileExists(atPath: appPath) else {
            setPhase(for: agent.id, phase: .idle)
            activeAlert = UranusAlert(
                agentId: agent.id,
                agentName: agent.name,
                summary: "未找到应用：\(appPath)",
                rawLog: "Missing bundle at \(appPath)",
                suggestsSyncConfig: false
            )
            return
        }

        let stepText = isRelaunch ? "正在重新拉起..." : "正在启动应用..."
        setPhase(for: agent.id, phase: isRelaunch ? .relaunching(step: stepText) : .launching(step: stepText))

        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        let appURL = URL(fileURLWithPath: appPath)

        do {
            _ = try await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
            try? await Task.sleep(nanoseconds: 250_000_000)
            refreshRunningStates()
            setPhase(for: agent.id, phase: .idle)
            Haptics.level()
        } catch {
            setPhase(for: agent.id, phase: .idle)
            activeAlert = UranusAlert(
                agentId: agent.id,
                agentName: agent.name,
                summary: "启动失败：\(error.localizedDescription)",
                rawLog: String(describing: error),
                suggestsSyncConfig: false
            )
        }
    }

    private func launchScriptAgent(agent: AgentConfig, isRelaunch: Bool, dismissOnSuccess: Bool) async {
        let scriptPath = agent.resolvedTargetPath
        guard FileManager.default.fileExists(atPath: scriptPath) else {
            setPhase(for: agent.id, phase: .idle)
            activeAlert = UranusAlert(
                agentId: agent.id,
                agentName: agent.name,
                summary: "找不到启动脚本：\(scriptPath)",
                rawLog: "Missing script at \(scriptPath)",
                suggestsSyncConfig: false
            )
            return
        }

        let initialStep = agent.requiresVircsProxy ? "校验 VIRCS 代理..." : "执行启动脚本..."
        setPhase(for: agent.id, phase: isRelaunch ? .relaunching(step: initialStep) : .launching(step: initialStep))

        // Prepare fresh per-launch log file so stdout/stderr never blocks Electron
        UranusPaths.ensureDirectories()
        let logURL = UranusPaths.logFileURL(for: agent.id)
        let header = "=== Uranus Launch [\(agent.name)] \(ISO8601DateFormatter().string(from: Date())) ===\n"
        try? header.write(to: logURL, atomically: true, encoding: .utf8)

        guard let logHandle = try? FileHandle(forWritingTo: logURL) else {
            setPhase(for: agent.id, phase: .idle)
            activeAlert = UranusAlert(
                agentId: agent.id,
                agentName: agent.name,
                summary: "无法写入启动日志文件",
                rawLog: "Cannot open \(logURL.path) for writing",
                suggestsSyncConfig: false
            )
            return
        }
        _ = try? logHandle.seekToEnd()

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [scriptPath]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = logHandle
        process.standardError = logHandle

        var env = ProcessInfo.processInfo.environment
        for key in EnvironmentSanitizer.inheritedProxyKeys {
            env.removeValue(forKey: key)
        }
        let defaultPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        if let existing = env["PATH"], !existing.isEmpty {
            env["PATH"] = "\(existing):\(defaultPath)"
        } else {
            env["PATH"] = defaultPath
        }
        env["HOME"] = FileManager.default.homeDirectoryForCurrentUser.path
        process.environment = env

        let exitBox = ProcessExitBox()
        process.terminationHandler = { proc in
            exitBox.recordExit(status: proc.terminationStatus)
            try? logHandle.close()
        }

        do {
            try process.run()
        } catch {
            try? logHandle.close()
            setPhase(for: agent.id, phase: .idle)
            activeAlert = UranusAlert(
                agentId: agent.id,
                agentName: agent.name,
                summary: "无法执行 zsh 脚本：\(error.localizedDescription)",
                rawLog: String(describing: error),
                suggestsSyncConfig: false
            )
            return
        }

        // Poll for app arrival or early script failure (max ~24s for slow preflight curl checks)
        let startTime = Date()
        while Date().timeIntervalSince(startTime) < 24.0 {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return }

            let elapsed = Date().timeIntervalSince(startTime)
            if agent.id == "antigravity" {
                if elapsed > 3.5 {
                    setPhase(for: agent.id, phase: isRelaunch ? .relaunching(step: "校验 Google 连通性...") : .launching(step: "校验 Google 连通性..."))
                } else if elapsed > 0.8 {
                    setPhase(for: agent.id, phase: isRelaunch ? .relaunching(step: "验证美国出口...") : .launching(step: "验证美国出口..."))
                }
            } else if elapsed > 1.2 {
                setPhase(for: agent.id, phase: isRelaunch ? .relaunching(step: "正在拉起主程序...") : .launching(step: "正在拉起主程序..."))
            }

            refreshRunningStates()
            if states[agent.id]?.isRunning == true {
                setPhase(for: agent.id, phase: .idle)
                Haptics.level()
                // Bring newly launched window cleanly to front
                if let app = findRunningApplications(for: agent).first {
                    bringApplicationToFront(app)
                }
                return
            }

            if let exitCode = exitBox.terminationStatus {
                // Give NSWorkspace a brief moment in case script spawned detached and exited 0
                if exitCode == 0 {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    refreshRunningStates()
                    if states[agent.id]?.isRunning == true {
                        setPhase(for: agent.id, phase: .idle)
                        Haptics.level()
                        return
                    }
                }
                setPhase(for: agent.id, phase: .idle)
                let rawLog = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
                let summary = Self.extractErrorSummary(from: rawLog, exitCode: exitCode)
                let suggestsSync = rawLog.contains("sync-global-tun-config.zsh")
                activeAlert = UranusAlert(
                    agentId: agent.id,
                    agentName: agent.name,
                    summary: summary,
                    rawLog: rawLog,
                    suggestsSyncConfig: suggestsSync
                )
                refreshProxyPortQuick()
                return
            }
        }

        // Timed out waiting for window to register, leave process alone and calm UI
        setPhase(for: agent.id, phase: .idle)
        refreshRunningStates()
    }

    private static func extractErrorSummary(from log: String, exitCode: Int32) -> String {
        let lines = log
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("=== Uranus Launch") }
        if let meaningful = lines.first(where: { !$0.hasPrefix("Check:") && !$0.hasPrefix("如刚改过") }) {
            return meaningful
        }
        if let last = lines.last {
            return last
        }
        switch exitCode {
        case 70:
            return "VIRCS 代理或网络出口检查未通过（退出码 70）"
        case 75:
            return "应用已在运行，请先完整退出后重试（退出码 75）"
        case 69:
            return "未找到目标应用或可执行文件（退出码 69）"
        default:
            return "启动脚本异常退出（退出码 \(exitCode)）"
        }
    }

    private func setPhase(for agentId: String, phase: LaunchPhase) {
        var state = states[agentId] ?? AgentRuntimeState()
        state.phase = phase
        states[agentId] = state
    }

    // MARK: - VIRCS Telemetry & Sync Helper

    func refreshProxyPortQuick() {
        let host = config.vircsProxyHost
        let port = config.vircsProxyPort
        Task { [weak self] in
            let reachable = await Task.detached(priority: .utility) {
                Self.tcpPortCheck(host: host, port: port, timeoutMs: 320)
            }.value
            self?.telemetry.proxyPortReady = reachable
        }
    }

    func runDeepTelemetryProbe() {
        guard !telemetry.isProbing else { return }
        Haptics.tap()
        telemetry.isProbing = true
        telemetry.note = "正在探测代理与出口..."

        let host = config.vircsProxyHost
        let port = config.vircsProxyPort
        let proxyURL = "http://\(host):\(port)"

        Task { [weak self] in
            let probeResult = await Task.detached(priority: .userInitiated) { () -> (Bool, String?, Int?, Int?) in
                let portOK = Self.tcpPortCheck(host: host, port: port, timeoutMs: 400)
                guard portOK else {
                    return (false, nil, nil, nil)
                }

                // 1. Check US egress via claude.ai trace
                let traceOut = Self.runCommandCapture(
                    "/usr/bin/curl",
                    arguments: [
                        "-q", "-4", "--proxy", proxyURL, "--noproxy", "",
                        "--connect-timeout", "4", "--max-time", "8",
                        "--fail", "--silent", "https://claude.ai/cdn-cgi/trace"
                    ]
                )
                var loc: String? = nil
                for line in traceOut.output.components(separatedBy: .newlines) {
                    if line.hasPrefix("loc=") {
                        loc = String(line.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
                        break
                    }
                }

                // 2. Check Google 204 + measure latency
                let t0 = Date()
                let googleOut = Self.runCommandCapture(
                    "/usr/bin/curl",
                    arguments: [
                        "-q", "-4", "--proxy", proxyURL, "--noproxy", "",
                        "--connect-timeout", "4", "--max-time", "8",
                        "--silent", "--output", "/dev/null",
                        "--write-out", "%{http_code}",
                        "https://www.google.com/generate_204"
                    ]
                )
                let elapsedMs = Int(Date().timeIntervalSince(t0) * 1000)
                let httpCode = Int(googleOut.output.trimmingCharacters(in: .whitespacesAndNewlines))
                return (true, loc, httpCode, elapsedMs)
            }.value

            guard let self else { return }
            let (portOK, loc, httpCode, elapsedMs) = probeResult
            self.telemetry.proxyPortReady = portOK
            self.telemetry.isProbing = false
            self.telemetry.lastCheckedAt = Date()

            guard portOK else {
                self.telemetry.egressLocation = nil
                self.telemetry.googleHttpCode = nil
                self.telemetry.latencyMs = nil
                self.telemetry.note = "本地端口 \(host):\(port) 未监听"
                return
            }

            self.telemetry.egressLocation = loc
            self.telemetry.googleHttpCode = httpCode
            self.telemetry.latencyMs = (httpCode == 204) ? elapsedMs : nil
            if loc == "US" && httpCode == 204, let ms = elapsedMs {
                self.telemetry.note = "链路正常 · 出口 US · \(ms)ms"
            } else if httpCode != 204 {
                self.telemetry.note = "Google 未通（HTTP \(httpCode.map(String.init) ?? "none")）"
            } else {
                self.telemetry.note = "当前出口：\(loc ?? "未知")"
            }
            Haptics.align()
        }
    }

    func runVircsSyncScript() {
        let scriptPath = (config.vircsSyncScript as NSString).expandingTildeInPath
        guard FileManager.default.fileExists(atPath: scriptPath) else {
            telemetry.note = "未找到同步脚本：\(scriptPath)"
            return
        }
        Haptics.tap()
        telemetry.isProbing = true
        telemetry.note = "正在同步 VIRCS 路由配置..."

        Task { [weak self] in
            let res = await Task.detached(priority: .userInitiated) {
                Self.runCommandCapture("/bin/zsh", arguments: [scriptPath])
            }.value
            guard let self else { return }
            self.telemetry.isProbing = false
            if res.status == 0 {
                self.telemetry.note = "路由配置已同步"
                self.activeAlert = nil
                self.runDeepTelemetryProbe()
            } else {
                let msg = res.output.trimmingCharacters(in: .whitespacesAndNewlines)
                self.telemetry.note = msg.isEmpty ? "同步失败（退出码 \(res.status)）" : msg
            }
        }
    }

    // MARK: - Saved Claude Reset Time (Persisted in UserDefaults)

    private static let resetTargetDefaultsKey = "uranus.claudeResetTargetTimestamp"
    private static let resetInputDefaultsKey = "uranus.claudeResetRawInput"

    private func loadSavedClaudeResetTime() {
        let ts = UserDefaults.standard.double(forKey: Self.resetTargetDefaultsKey)
        let raw = UserDefaults.standard.string(forKey: Self.resetInputDefaultsKey) ?? ""
        if ts > 0 {
            let savedDate = Date(timeIntervalSince1970: ts)
            // Keep if still upcoming (or within 10 minutes after reset)
            if savedDate.timeIntervalSinceNow > -600 {
                claudeResetTargetDate = savedDate
                claudeResetRawInput = raw
            } else {
                clearClaudeResetTime()
            }
        }
    }

    func updateClaudeResetInput(_ input: String) {
        claudeResetRawInput = input
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            clearClaudeResetTime()
            return
        }
        if let converted = USTimeConverter.convertToBeijing(trimmed, now: now) {
            claudeResetTargetDate = converted.targetDate
            UserDefaults.standard.set(converted.targetDate.timeIntervalSince1970, forKey: Self.resetTargetDefaultsKey)
            UserDefaults.standard.set(trimmed, forKey: Self.resetInputDefaultsKey)
        }
    }

    func clearClaudeResetTime() {
        claudeResetTargetDate = nil
        claudeResetRawInput = ""
        UserDefaults.standard.removeObject(forKey: Self.resetTargetDefaultsKey)
        UserDefaults.standard.removeObject(forKey: Self.resetInputDefaultsKey)
    }

    var activeClaudeResetInfo: ConvertedResetTime? {
        guard let target = claudeResetTargetDate else { return nil }
        // Auto-hide once more than 10 minutes past the reset time
        if target.timeIntervalSince(now) < -600 {
            return nil
        }
        return USTimeConverter.formatTargetDate(target, now: now)
    }

    // MARK: - Local Version & Native In-App Update Trigger

    private func resolveAppVersion(for agent: AgentConfig, runningApp: NSRunningApplication?) -> String? {
        if let cached = cachedAppVersions[agent.id] {
            return cached
        }
        var candidateURLs: [URL] = []
        if let bundleURL = runningApp?.bundleURL {
            candidateURLs.append(bundleURL)
        }
        if agent.launchType == .app {
            candidateURLs.append(URL(fileURLWithPath: agent.resolvedTargetPath))
        }
        for bid in agent.bundleIdentifiers {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
                candidateURLs.append(url)
            }
        }

        for url in candidateURLs {
            if let bundle = Bundle(url: url),
               let shortVersion = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
               !shortVersion.isEmpty {
                cachedAppVersions[agent.id] = shortVersion
                return shortVersion
            }
        }
        return nil
    }

    func showStatusToast(_ message: String, duration: TimeInterval = 3.2) {
        statusToast = message
        toastClearTask?.cancel()
        toastClearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.statusToast = nil
        }
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func ensureAccessibilityPermission(agentId: String, agentName: String) -> Bool {
        if AXIsProcessTrusted() {
            return true
        }
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        activeAlert = UranusAlert(
            agentId: agentId,
            agentName: agentName,
            title: "需要辅助功能权限",
            summary: "触发应用内置「检查更新」需要一次辅助功能授权：请在系统设置中勾选 Uranus 后重试。",
            rawLog: "AXIsProcessTrusted() == false",
            suggestsSyncConfig: false,
            suggestsAccessibilitySettings: true
        )
        return false
    }

    func checkForUpdates(agent: AgentConfig) {
        activeAlert = nil
        guard let app = findRunningApplications(for: agent).first else {
            showStatusToast("请先启动 \(agent.name) 再检查更新")
            Haptics.tap()
            return
        }
        guard ensureAccessibilityPermission(agentId: agent.id, agentName: agent.name) else {
            return
        }

        Haptics.align()
        bringApplicationToFront(app)

        let result = Self.pressUpdateMenuItem(pid: app.processIdentifier)
        switch result {
        case .triggeredUpdate:
            showStatusToast("已唤起 \(agent.name) 检查更新")
        case .triggeredAboutFallback:
            showStatusToast("已打开 \(agent.name)「关于」页检查更新")
        case .notFound(let inspected):
            activeAlert = UranusAlert(
                agentId: agent.id,
                agentName: agent.name,
                title: "\(agent.name) 检查更新",
                summary: "未在 \(agent.name) 菜单栏中找到「检查更新」项，请在应用内手动检查。",
                rawLog: "No matching update menu item found for pid \(app.processIdentifier).\nInspected app menu: \(inspected.joined(separator: ", "))",
                suggestsSyncConfig: false
            )
        }
    }

    func checkAllRunningForUpdates() {
        activeAlert = nil
        let runningAgents = config.agents.compactMap { agent -> (AgentConfig, NSRunningApplication)? in
            guard let app = findRunningApplications(for: agent).first else { return nil }
            return (agent, app)
        }

        guard !runningAgents.isEmpty else {
            showStatusToast("请先启动至少一个 Agent 再检查更新")
            Haptics.tap()
            return
        }

        guard ensureAccessibilityPermission(agentId: "uranus", agentName: "检查更新") else {
            return
        }

        Haptics.tap()
        var triggeredNames: [String] = []
        var lastApp: NSRunningApplication? = nil

        for (agent, app) in runningAgents {
            switch Self.pressUpdateMenuItem(pid: app.processIdentifier) {
            case .triggeredUpdate, .triggeredAboutFallback:
                triggeredNames.append(agent.name)
                lastApp = app
            case .notFound:
                break
            }
        }

        if triggeredNames.isEmpty {
            activeAlert = UranusAlert(
                agentId: "uranus",
                agentName: "检查更新",
                title: "检查更新",
                summary: "未在当前运行的应用菜单中找到「检查更新」项。",
                rawLog: "Checked \(runningAgents.count) running apps via AXUIElement, none matched update menu items.",
                suggestsSyncConfig: false
            )
        } else {
            if let lastApp {
                bringApplicationToFront(lastApp)
            }
            showStatusToast("已触发 \(triggeredNames.count) 个应用检查更新")
            Haptics.level()
        }
    }

    private enum UpdateMenuTriggerResult {
        case triggeredUpdate
        case triggeredAboutFallback
        case notFound(inspectedAppMenu: [String])
    }

    nonisolated private static func pressUpdateMenuItem(pid: pid_t) -> UpdateMenuTriggerResult {
        let appElement = AXUIElementCreateApplication(pid)
        var menuBarObj: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXMenuBarAttribute as CFString, &menuBarObj) == .success,
              let menuBarObj else {
            return .notFound(inspectedAppMenu: [])
        }
        let menuBar = menuBarObj as! AXUIElement

        var barItemsObj: CFTypeRef?
        guard AXUIElementCopyAttributeValue(menuBar, kAXChildrenAttribute as CFString, &barItemsObj) == .success,
              let barItems = barItemsObj as? [AXUIElement],
              barItems.count > 1 else {
            return .notFound(inspectedAppMenu: [])
        }

        let directKeywords = [
            "check for update",
            "restart to update",
            "relaunch to update",
            "install update",
            "software update",
            "update chatgpt",
            "检查更新",
            "重新启动以更新",
            "重启并更新",
            "重启以更新",
            "更新 chatgpt",
            "安装更新",
            "软件更新"
        ]

        var aboutFallbackItem: AXUIElement? = nil
        var inspectedAppMenu: [String] = []

        // Scan application menu first (index 1), then remaining top-level menus (e.g., Help)
        for (barIdx, barItem) in barItems.dropFirst().enumerated() {
            var submenusObj: CFTypeRef?
            guard AXUIElementCopyAttributeValue(barItem, kAXChildrenAttribute as CFString, &submenusObj) == .success,
                  let submenus = submenusObj as? [AXUIElement] else {
                continue
            }
            for submenu in submenus {
                var menuItemsObj: CFTypeRef?
                guard AXUIElementCopyAttributeValue(submenu, kAXChildrenAttribute as CFString, &menuItemsObj) == .success,
                      let menuItems = menuItemsObj as? [AXUIElement] else {
                    continue
                }
                for item in menuItems {
                    var titleObj: CFTypeRef?
                    if AXUIElementCopyAttributeValue(item, kAXTitleAttribute as CFString, &titleObj) == .success,
                       let title = titleObj as? String,
                       !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        if barIdx == 0 {
                            inspectedAppMenu.append(title)
                        }
                        let lower = title.lowercased()
                        let isDirectMatch = directKeywords.contains(where: { lower.contains($0) })
                            || (lower.contains("check") && lower.contains("update"))
                            || (lower.contains("检查") && lower.contains("更新"))
                        if isDirectMatch {
                            if AXUIElementPerformAction(item, kAXPressAction as CFString) == .success {
                                return .triggeredUpdate
                            }
                        }
                        // Chromium-based apps (e.g. ChatGPT Atlas) trigger update checks via "About ..." in App Menu
                        if barIdx == 0 && aboutFallbackItem == nil {
                            if lower.hasPrefix("about ") || lower.hasPrefix("关于") {
                                aboutFallbackItem = item
                            }
                        }
                    }
                }
            }
        }

        if let aboutItem = aboutFallbackItem,
           AXUIElementPerformAction(aboutItem, kAXPressAction as CFString) == .success {
            return .triggeredAboutFallback
        }
        return .notFound(inspectedAppMenu: inspectedAppMenu)
    }

    // MARK: - Isolated US Residential Chrome (Claude Login Companion)

    nonisolated private static let claudeChromeProcessPattern = "/Applications/Google Chrome\\.app/Contents/MacOS/Google Chrome.*ClaudeResidentialProfile-"

    func refreshClaudeChromeState() {
        Task { [weak self] in
            let pid = await Task.detached(priority: .utility) {
                Self.findMainPid(pattern: Self.claudeChromeProcessPattern)
            }.value
            guard let self else { return }
            self.claudeChromePid = pid
            self.isClaudeChromeRunning = (pid != nil)
        }
    }

    func triggerClaudeChrome() {
        guard !isClaudeChromeLaunching else { return }
        activeAlert = nil

        Task { [weak self] in
            guard let self else { return }
            let existingPid = await Task.detached(priority: .userInitiated) {
                Self.findMainPid(pattern: Self.claudeChromeProcessPattern)
            }.value

            if let pid = existingPid,
               let app = NSRunningApplication(processIdentifier: pid),
               !app.isTerminated {
                self.claudeChromePid = pid
                self.isClaudeChromeRunning = true
                Haptics.align()
                self.bringApplicationToFront(app, allowOpenReopen: false)
                return
            }

            await self.launchClaudeChromeScript()
        }
    }

    private func launchClaudeChromeScript() async {
        let scriptPath = config.resolvedClaudeChromeScript
        guard FileManager.default.fileExists(atPath: scriptPath) else {
            activeAlert = UranusAlert(
                agentId: "claude-chrome",
                agentName: "美区 Chrome",
                summary: "找不到启动脚本：\(scriptPath)",
                rawLog: "Missing script at \(scriptPath)",
                suggestsSyncConfig: false
            )
            return
        }

        Haptics.tap()
        isClaudeChromeLaunching = true

        UranusPaths.ensureDirectories()
        let logURL = UranusPaths.logFileURL(for: "claude-chrome")
        let header = "=== Uranus Launch [美区 Chrome] \(ISO8601DateFormatter().string(from: Date())) ===\n"
        try? header.write(to: logURL, atomically: true, encoding: .utf8)

        guard let logHandle = try? FileHandle(forWritingTo: logURL) else {
            isClaudeChromeLaunching = false
            activeAlert = UranusAlert(
                agentId: "claude-chrome",
                agentName: "美区 Chrome",
                summary: "无法写入启动日志文件",
                rawLog: "Cannot open \(logURL.path) for writing",
                suggestsSyncConfig: false
            )
            return
        }
        _ = try? logHandle.seekToEnd()

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [scriptPath]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = logHandle
        process.standardError = logHandle

        var env = ProcessInfo.processInfo.environment
        for key in EnvironmentSanitizer.inheritedProxyKeys {
            env.removeValue(forKey: key)
        }
        let defaultPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        if let existing = env["PATH"], !existing.isEmpty {
            env["PATH"] = "\(existing):\(defaultPath)"
        } else {
            env["PATH"] = defaultPath
        }
        env["HOME"] = FileManager.default.homeDirectoryForCurrentUser.path
        process.environment = env

        let exitBox = ProcessExitBox()
        process.terminationHandler = { proc in
            exitBox.recordExit(status: proc.terminationStatus)
            try? logHandle.close()
        }

        do {
            try process.run()
        } catch {
            try? logHandle.close()
            isClaudeChromeLaunching = false
            activeAlert = UranusAlert(
                agentId: "claude-chrome",
                agentName: "美区 Chrome",
                summary: "无法执行 Chrome 启动脚本：\(error.localizedDescription)",
                rawLog: String(describing: error),
                suggestsSyncConfig: false
            )
            return
        }

        let startTime = Date()
        while Date().timeIntervalSince(startTime) < 12.0 {
            try? await Task.sleep(nanoseconds: 250_000_000)

            let pid = await Task.detached(priority: .utility) {
                Self.findMainPid(pattern: Self.claudeChromeProcessPattern)
            }.value

            if let pid {
                claudeChromePid = pid
                isClaudeChromeRunning = true
                isClaudeChromeLaunching = false
                Haptics.level()
                if let app = NSRunningApplication(processIdentifier: pid) {
                    bringApplicationToFront(app, allowOpenReopen: false)
                }
                return
            }

            if let exitCode = exitBox.terminationStatus {
                if exitCode == 0 {
                    try? await Task.sleep(nanoseconds: 450_000_000)
                    let latePid = await Task.detached(priority: .utility) {
                        Self.findMainPid(pattern: Self.claudeChromeProcessPattern)
                    }.value
                    claudeChromePid = latePid
                    isClaudeChromeRunning = (latePid != nil)
                    isClaudeChromeLaunching = false
                    Haptics.level()
                    if let latePid, let app = NSRunningApplication(processIdentifier: latePid) {
                        bringApplicationToFront(app, allowOpenReopen: false)
                    }
                    return
                }

                isClaudeChromeLaunching = false
                let rawLog = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
                let summary = Self.extractErrorSummary(from: rawLog, exitCode: exitCode)
                activeAlert = UranusAlert(
                    agentId: "claude-chrome",
                    agentName: "美区 Chrome",
                    summary: summary,
                    rawLog: rawLog,
                    suggestsSyncConfig: rawLog.contains("sync-global-tun-config.zsh")
                )
                refreshProxyPortQuick()
                return
            }
        }

        isClaudeChromeLaunching = false
        refreshClaudeChromeState()
    }

    // MARK: - Low-Level Helpers (Nonisolated)

    nonisolated private static func findMainPid(pattern: String) -> pid_t? {
        let res = runCommandCapture("/usr/bin/pgrep", arguments: ["-f", pattern])
        guard res.status == 0 else { return nil }
        for line in res.output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if let pid = Int32(trimmed), pid > 0 {
                return pid_t(pid)
            }
        }
        return nil
    }

    nonisolated private static func pgrepMatches(pattern: String) async -> Bool {
        let res = runCommandCapture("/usr/bin/pgrep", arguments: ["-f", pattern])
        return res.status == 0
    }

    nonisolated private static func runCommandCapture(_ launchPath: String, arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let text = String(data: data, encoding: .utf8) ?? ""
            return (process.terminationStatus, text)
        } catch {
            return (-1, error.localizedDescription)
        }
    }

    nonisolated private static func tcpPortCheck(host: String, port: UInt16, timeoutMs: Int32) -> Bool {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else { return false }

        let connectRes = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }

        if connectRes == 0 {
            return true
        }
        guard errno == EINPROGRESS else { return false }

        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let pollRes = Darwin.poll(&pfd, 1, timeoutMs)
        guard pollRes > 0 else { return false }

        var soError: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        if getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &len) == 0 {
            return soError == 0
        }
        return false
    }
}

/// Thread-safe box to capture process termination status across terminationHandler callback.
private final class ProcessExitBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _status: Int32?

    var terminationStatus: Int32? {
        lock.lock()
        defer { lock.unlock() }
        return _status
    }

    func recordExit(status: Int32) {
        lock.lock()
        _status = status
        lock.unlock()
    }
}
