import Foundation

enum AgentIconKind: String, Codable, CaseIterable {
    case claude
    case antigravity
    case chatgpt
    case deepseek
    case opencodex
    case custom
}

enum AgentLaunchType: String, Codable {
    case script
    case app
}

struct AgentConfig: Identifiable, Codable, Equatable {
    let id: String
    var name: String
    var subtitle: String
    var icon: AgentIconKind
    var launchType: AgentLaunchType
    /// For `.script`: path to `.zsh` script (supports `~`). For `.app`: path to `.app` bundle.
    var targetPath: String
    /// Bundle identifiers used to detect running state & bring app to front.
    var bundleIdentifiers: [String]
    /// Optional fallback regex for pgrep (useful for Electron helpers / dual-name apps).
    var processPattern: String?
    /// Indicates whether this agent relies on the local VIRCS proxy.
    var requiresVircsProxy: Bool

    var resolvedTargetPath: String {
        (targetPath as NSString).expandingTildeInPath
    }
}

struct UranusConfig: Codable, Equatable {
    var vircsProxyHost: String
    var vircsProxyPort: UInt16
    var vircsSyncScript: String
    var claudeChromeScript: String?
    var agents: [AgentConfig]

    static let defaultClaudeChromeScript = "~/.config/vircs-claude/launch-claude-chrome.zsh"

    var effectiveClaudeChromeScript: String {
        let trimmed = claudeChromeScript?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? Self.defaultClaudeChromeScript : trimmed
    }

    var resolvedClaudeChromeScript: String {
        (effectiveClaudeChromeScript as NSString).expandingTildeInPath
    }

    static let defaultConfig = UranusConfig(
        vircsProxyHost: "127.0.0.1",
        vircsProxyPort: 17891,
        vircsSyncScript: "~/.config/vircs-claude/sync-global-tun-config.zsh",
        claudeChromeScript: defaultClaudeChromeScript,
        agents: [
            AgentConfig(
                id: "claude",
                name: "Claude",
                subtitle: "VIRCS 代理启动",
                icon: .claude,
                launchType: .script,
                targetPath: "~/.config/vircs-claude/launch-claude-app.zsh",
                bundleIdentifiers: ["com.anthropic.claudefordesktop"],
                processPattern: "/Claude\\.app/Contents/",
                requiresVircsProxy: true
            ),
            AgentConfig(
                id: "antigravity",
                name: "Antigravity",
                subtitle: "VIRCS 代理启动",
                icon: .antigravity,
                launchType: .script,
                targetPath: "~/.config/vircs-claude/launch-antigravity-app.zsh",
                bundleIdentifiers: ["com.google.antigravity"],
                processPattern: "/(Antigravity|哈基米)\\.app/Contents/MacOS/Antigravity([[:space:]]|$)",
                requiresVircsProxy: true
            ),
            AgentConfig(
                id: "chatgpt",
                name: "ChatGPT",
                subtitle: "原生桌面端",
                icon: .chatgpt,
                launchType: .app,
                targetPath: "/Applications/ChatGPT.app",
                bundleIdentifiers: ["com.openai.codex", "com.openai.chat"],
                processPattern: nil,
                requiresVircsProxy: false
            ),
            AgentConfig(
                id: "deepseek",
                name: "DeepSeek Harness",
                subtitle: "原生桌面端",
                icon: .deepseek,
                launchType: .app,
                targetPath: "/Applications/DeepSeek Harness.app",
                bundleIdentifiers: ["com.deepseek.dsh"],
                processPattern: nil,
                requiresVircsProxy: false
            ),
            AgentConfig(
                id: "opencodex",
                name: "OpenCodex",
                subtitle: "原生桌面端",
                icon: .opencodex,
                launchType: .app,
                targetPath: "/Applications/OpenCodex.app",
                bundleIdentifiers: ["com.opencodex.desktop"],
                processPattern: nil,
                requiresVircsProxy: false
            )
        ]
    )
}

enum LaunchPhase: Equatable {
    case idle
    case launching(step: String)
    case relaunching(step: String)
    case stopping

    var isBusy: Bool {
        switch self {
        case .idle:
            return false
        case .launching, .relaunching, .stopping:
            return true
        }
    }

    var statusLabel: String? {
        switch self {
        case .idle:
            return nil
        case .launching(let step), .relaunching(let step):
            return step
        case .stopping:
            return "正在优雅退出..."
        }
    }
}

struct AgentRuntimeState: Equatable {
    var isRunning: Bool = false
    var pid: pid_t? = nil
    var startDate: Date? = nil
    var appVersion: String? = nil
    var phase: LaunchPhase = .idle

    func formattedUptime(now: Date = Date()) -> String? {
        guard isRunning, let startDate else { return nil }
        let elapsed = max(0, Int(now.timeIntervalSince(startDate)))
        if elapsed < 60 {
            return "刚刚启动"
        }
        let minutes = (elapsed / 60) % 60
        let hours = elapsed / 3600
        if hours == 0 {
            return "已运行 \(minutes)m"
        }
        if hours < 24 {
            return String(format: "已运行 %dh %02dm", hours, minutes)
        }
        let days = hours / 24
        let remHours = hours % 24
        return "已运行 \(days)d \(remHours)h"
    }
}

struct VircsTelemetry: Equatable {
    var proxyPortReady: Bool = false
    var isProbing: Bool = false
    var egressLocation: String? = nil
    var googleHttpCode: Int? = nil
    var latencyMs: Int? = nil
    var lastCheckedAt: Date? = nil
    var note: String? = nil
}

struct UranusAlert: Identifiable, Equatable {
    let id = UUID()
    let agentId: String
    let agentName: String
    var title: String? = nil
    let summary: String
    let rawLog: String
    let suggestsSyncConfig: Bool
    var suggestsAccessibilitySettings: Bool = false

    var displayTitle: String {
        title ?? "\(agentName) 启动中断"
    }
}

enum UranusPaths {
    private static var container: String {
        Bundle.main.bundleIdentifier == "io.github.hzldex.uranus.hub" ? "Uranus Hub" : "Uranus"
    }

    static var appSupportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent(container, isDirectory: true)
    }

    static var configFileURL: URL {
        appSupportDir.appendingPathComponent("config.json")
    }

    static var logsDir: URL {
        let base = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("Logs", isDirectory: true).appendingPathComponent(container, isDirectory: true)
    }

    static func logFileURL(for agentId: String) -> URL {
        logsDir.appendingPathComponent("\(agentId).log")
    }

    static func ensureDirectories() {
        try? FileManager.default.createDirectory(at: appSupportDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
    }
}

// MARK: - US Eastern (Claude TZ) <-> China Mainland Time Converter

struct ConvertedResetTime: Equatable {
    let targetDate: Date
    let sourceLabel: String       // e.g. "3:10 AM EST"
    let beijingDayLabel: String   // e.g. "今天" / "明天"
    let beijingDateText: String   // e.g. "12月14日"
    let beijingTimeText: String   // e.g. "16:10"
    let countdownText: String     // e.g. "约 14 分钟后"

    var fullChineseLabel: String {
        if beijingDayLabel == beijingDateText {
            return "\(beijingDateText) \(beijingTimeText)"
        }
        return "\(beijingDayLabel) \(beijingDateText) \(beijingTimeText)"
    }
}

enum USTimeConverter {
    static let nyTimeZone = TimeZone(identifier: "America/New_York") ?? TimeZone(secondsFromGMT: -5 * 3600)!
    static let cnTimeZone = TimeZone(identifier: "Asia/Shanghai") ?? TimeZone(secondsFromGMT: 8 * 3600)!

    static func isDaylightSaving(at date: Date = Date()) -> Bool {
        nyTimeZone.isDaylightSavingTime(for: date)
    }

    static func nyAbbreviation(at date: Date = Date()) -> String {
        isDaylightSaving(at: date) ? "EDT" : "EST"
    }

    static func dstChineseLabel(at date: Date = Date()) -> String {
        isDaylightSaving(at: date) ? "夏令时" : "冬令时"
    }

    static func offsetHoursToBeijing(at date: Date = Date()) -> Int {
        (cnTimeZone.secondsFromGMT(for: date) - nyTimeZone.secondsFromGMT(for: date)) / 3600
    }

    static func formattedNYNow(at date: Date = Date()) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = nyTimeZone
        fmt.dateFormat = "h:mm a"
        return fmt.string(from: date)
    }

    static func formattedBeijingNow(at date: Date = Date()) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "zh_CN")
        fmt.timeZone = cnTimeZone
        fmt.dateFormat = "HH:mm"
        return fmt.string(from: date)
    }

    /// Parses Claude-style US Eastern time strings such as:
    /// "Resets at 3:10 AM", "3:10am", "3 PM", "15:10", "03:10"
    static func convertToBeijing(_ rawInput: String, now: Date = Date()) -> ConvertedResetTime? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Prefer matches with explicit AM/PM or colon so stray numbers are ignored
        let patterns = [
            #"(?i)\b(\d{1,2})(?::(\d{2}))?\s*(am|pm)\b"#,
            #"\b(\d{1,2}):(\d{2})\b"#
        ]

        var matchedHour: Int?
        var matchedMinute: Int = 0
        var matchedAmPm: String?

        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let ns = trimmed as NSString
            let range = NSRange(location: 0, length: ns.length)
            if let match = regex.firstMatch(in: trimmed, range: range) {
                let hRange = match.range(at: 1)
                guard hRange.location != NSNotFound,
                      let hVal = Int(ns.substring(with: hRange)) else { continue }

                var mVal = 0
                if match.numberOfRanges > 2 {
                    let mRange = match.range(at: 2)
                    if mRange.location != NSNotFound, let parsedM = Int(ns.substring(with: mRange)) {
                        mVal = parsedM
                    }
                }

                var ampm: String? = nil
                if match.numberOfRanges > 3 {
                    let apRange = match.range(at: 3)
                    if apRange.location != NSNotFound {
                        ampm = ns.substring(with: apRange).lowercased()
                    }
                }

                if let ampm {
                    guard (1...12).contains(hVal), (0...59).contains(mVal) else { continue }
                    if ampm == "am" {
                        matchedHour = (hVal == 12) ? 0 : hVal
                    } else {
                        matchedHour = (hVal == 12) ? 12 : (hVal + 12)
                    }
                    matchedMinute = mVal
                    matchedAmPm = ampm
                    break
                } else {
                    guard (0...23).contains(hVal), (0...59).contains(mVal) else { continue }
                    matchedHour = hVal
                    matchedMinute = mVal
                    break
                }
            }
        }

        guard let hour24 = matchedHour else { return nil }

        var nyCal = Calendar(identifier: .gregorian)
        nyCal.timeZone = nyTimeZone

        var comps = nyCal.dateComponents([.year, .month, .day], from: now)
        comps.hour = hour24
        comps.minute = matchedMinute
        comps.second = 0

        guard var targetDate = nyCal.date(from: comps) else { return nil }
        // If that NY time already passed today (> 60s ago), roll forward to tomorrow's reset
        if targetDate.timeIntervalSince(now) < -60 {
            if let nextDay = nyCal.date(byAdding: .day, value: 1, to: targetDate) {
                targetDate = nextDay
            }
        }

        let nyFmt = DateFormatter()
        nyFmt.locale = Locale(identifier: "en_US_POSIX")
        nyFmt.timeZone = nyTimeZone
        nyFmt.dateFormat = matchedAmPm != nil ? "h:mm a" : "HH:mm"
        let srcLabel = "\(nyFmt.string(from: targetDate)) \(nyAbbreviation(at: targetDate))"

        return formatTargetDate(targetDate, sourceLabel: srcLabel, now: now)
    }

    static func formatTargetDate(_ targetDate: Date, sourceLabel: String = "", now: Date = Date()) -> ConvertedResetTime {
        var cnCal = Calendar(identifier: .gregorian)
        cnCal.timeZone = cnTimeZone

        let cnTimeFmt = DateFormatter()
        cnTimeFmt.locale = Locale(identifier: "zh_CN")
        cnTimeFmt.timeZone = cnTimeZone
        cnTimeFmt.dateFormat = "HH:mm"
        let bjTime = cnTimeFmt.string(from: targetDate)

        let dateFmt = DateFormatter()
        dateFmt.locale = Locale(identifier: "zh_CN")
        dateFmt.timeZone = cnTimeZone
        dateFmt.dateFormat = "M月d日"
        let bjDate = dateFmt.string(from: targetDate)

        let dayLabel: String
        if cnCal.isDate(targetDate, inSameDayAs: now) {
            dayLabel = "今天"
        } else if let tomorrow = cnCal.date(byAdding: .day, value: 1, to: now),
                  cnCal.isDate(targetDate, inSameDayAs: tomorrow) {
            dayLabel = "明天"
        } else {
            dayLabel = bjDate
        }

        let deltaSeconds = Int(targetDate.timeIntervalSince(now))
        let countdown: String
        if deltaSeconds <= 0 {
            countdown = "已重置"
        } else if deltaSeconds < 60 {
            countdown = "即将重置"
        } else if deltaSeconds < 3600 {
            countdown = "约 \(deltaSeconds / 60) 分钟后"
        } else {
            let hrs = deltaSeconds / 3600
            let mins = (deltaSeconds % 3600) / 60
            countdown = mins == 0 ? "约 \(hrs) 小时后" : "约 \(hrs) 小时 \(mins) 分钟后"
        }

        return ConvertedResetTime(
            targetDate: targetDate,
            sourceLabel: sourceLabel,
            beijingDayLabel: dayLabel,
            beijingDateText: bjDate,
            beijingTimeText: bjTime,
            countdownText: countdown
        )
    }
}
