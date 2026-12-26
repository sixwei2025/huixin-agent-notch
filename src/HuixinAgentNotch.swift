import AppKit
import Combine
import Foundation
import SQLite3
import SwiftUI

// MARK: - User Configuration (~/.config/huixin-agent-notch/config.json)

struct NotchUserConfig: Codable {
    var brandTitle: String = "汇芯 · AI 监工"
    var soundEnabled: Bool = true
    var customServiceName: String = ""
    var customServiceURL: String = ""
    var watchAntigravityDB: Bool = true

    static let configDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/huixin-agent-notch", isDirectory: true)
    static let configFile = configDir.appendingPathComponent("config.json")

    static func loadOrCreate() -> NotchUserConfig {
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: configFile),
           let cfg = try? JSONDecoder().decode(NotchUserConfig.self, from: data) {
            return cfg
        }
        let def = NotchUserConfig()
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(def) {
            try? data.write(to: configFile)
        }
        return def
    }
}

// MARK: - Models

enum AgentState: String, Codable, Equatable {
    case waiting   // Needs human confirmation / approval
    case working   // Actively running / thinking / rendering
    case done      // Recently finished
    case standby   // App online & idle

    var label: String {
        switch self {
        case .waiting: return "等你确认"
        case .working: return "运行中"
        case .done: return "刚完成"
        case .standby: return "在线待命"
        }
    }

    var sortOrder: Int {
        switch self {
        case .waiting: return 0
        case .working: return 1
        case .done: return 2
        case .standby: return 3
        }
    }

    var color: Color {
        switch self {
        case .waiting: return Color(red: 0.98, green: 0.64, blue: 0.14)
        case .working: return Color(red: 0.18, green: 0.85, blue: 0.52)
        case .done: return Color(red: 0.36, green: 0.72, blue: 1.00)
        case .standby: return Color(white: 0.56)
        }
    }
}

struct AgentItem: Identifiable, Equatable {
    let id: String
    let name: String
    let role: String
    var state: AgentState
    var detail: String
    let iconSymbol: String
    let bundleId: String?
    let pid: Int32?
    let cpuPercent: Double
    let isEvent: Bool
    let eventFile: String?
    let openURL: String?
    let updatedAt: Date
}

struct HookEventPayload: Codable {
    let id: String?
    let agent: String
    let state: String
    let title: String?
    let detail: String?
    let bundleId: String?
    let openURL: String?
    let timestamp: Double?
}

struct NotchToast: Equatable {
    let id: String
    let agent: String
    let message: String
    let state: AgentState
    let bundleId: String?
    let eventFile: String?
}

enum IslandDisplayMode: Equatable {
    case compact
    case toast
    case expanded
}

// MARK: - Helper Utilities

enum ShellHelper {
    static func run(_ path: String, args: [String], timeout: TimeInterval = 2.0) -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            return ""
        }
        let deadline = Date().addingTimeInterval(timeout)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if proc.isRunning {
            proc.terminate()
            return ""
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8) ?? ""
    }
}

// MARK: - ViewModel / Scanner

@MainActor
final class NotchStore: ObservableObject {
    @Published var mode: IslandDisplayMode = .compact
    @Published var agents: [AgentItem] = []
    @Published var activeToast: NotchToast? = nil
    @Published var isPinned: Bool = false
    @Published var soundEnabled: Bool = true
    @Published var cpuSummary: String = "CPU --%"
    @Published var feedbackBanner: String? = nil
    @Published var hasHardwareNotch: Bool = true
    @Published var notchWidth: CGFloat = 179
    @Published var notchHeight: CGFloat = 32
    @Published var wavePhase: CGFloat = 0

    let config: NotchUserConfig
    let eventsDir: URL
    let baseDir: URL

    private var scanTimer: Timer?
    private var waveTimer: Timer?
    private var toastDismissWork: DispatchWorkItem?
    private var previousWorkingSince: [String: Date] = [:]
    private var previousWorkingNames: [String: String] = [:]
    private var recentlyFinished: [String: (name: String, detail: String, state: AgentState, until: Date)] = [:]
    private var seenEventKeys: Set<String> = []
    private var lastDemoIndex: Int = 0

    var workingCount: Int { agents.filter { $0.state == .working }.count }
    var waitingCount: Int { agents.filter { $0.state == .waiting }.count }
    var onlineCount: Int { agents.count }

    var headlineState: AgentState {
        if waitingCount > 0 { return .waiting }
        if workingCount > 0 { return .working }
        if agents.contains(where: { $0.state == .done }) { return .done }
        return .standby
    }

    init() {
        self.config = NotchUserConfig.loadOrCreate()
        self.soundEnabled = config.soundEnabled
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.baseDir = home.appendingPathComponent(".huixin-agent-notch", isDirectory: true)
        self.eventsDir = baseDir.appendingPathComponent("events", isDirectory: true)
        try? FileManager.default.createDirectory(at: eventsDir, withIntermediateDirectories: true)
        installNotifyScriptIfNeeded()
        refreshScreenGeometry()
        startTimers()
        triggerScan()
    }

    func refreshScreenGeometry() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let safeTop = screen.safeAreaInsets.top
        if safeTop > 0,
           let auxL = screen.auxiliaryTopLeftArea,
           let auxR = screen.auxiliaryTopRightArea {
            let gap = max(140, auxR.minX - auxL.maxX)
            self.hasHardwareNotch = true
            self.notchWidth = gap
            self.notchHeight = safeTop
        } else {
            self.hasHardwareNotch = false
            self.notchWidth = 148
            self.notchHeight = 32
        }
    }

    private func installNotifyScriptIfNeeded() {
        let scriptURL = baseDir.appendingPathComponent("notify.sh")
        let script = """
        #!/usr/bin/env bash
        # HuixinAgentNotch status push helper (Claude Code / Codex / Shell hooks)
        # Usage: ~/.huixin-agent-notch/notify.sh <agent> <working|waiting|done|clear> "<message>" [id]
        set -euo pipefail
        AGENT="${1:-Claude Code}"
        STATE="${2:-waiting}"
        DETAIL="${3:-等待确认授权}"
        EVENT_ID="${4:-$(echo "$AGENT" | tr '[:upper:] ' '[:lower:]-')}"
        DIR="$HOME/.huixin-agent-notch/events"
        mkdir -p "$DIR"
        FILE="$DIR/${EVENT_ID}.json"
        if [ "$STATE" = "clear" ]; then
          rm -f "$FILE"
          exit 0
        fi
        TS=$(date +%s)
        python3 - "$FILE" "$EVENT_ID" "$AGENT" "$STATE" "$DETAIL" "$TS" <<'PY'
        import json, sys
        path, eid, agent, state, detail, ts = sys.argv[1:]
        with open(path, "w", encoding="utf-8") as f:
            json.dump({
                "id": eid,
                "agent": agent,
                "state": state,
                "detail": detail,
                "timestamp": float(ts)
            }, f, ensure_ascii=False, indent=2)
        PY
        """
        if !FileManager.default.fileExists(atPath: scriptURL.path) {
            try? script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        }
    }

    private func startTimers() {
        scanTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.triggerScan()
            }
        }
        waveTimer = Timer.scheduledTimer(withTimeInterval: 0.14, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.workingCount > 0 || self.waitingCount > 0 || self.mode != .compact {
                    self.wavePhase += 0.45
                    if self.wavePhase > 1000 { self.wavePhase = 0 }
                }
            }
        }
    }

    func triggerScan() {
        let eventsDirPath = eventsDir.path
        let watchAG = config.watchAntigravityDB
        let customName = config.customServiceName
        let customURL = config.customServiceURL
        let runningAppsSnapshot: [(name: String, bundleId: String, pid: Int32)] =
            NSWorkspace.shared.runningApplications.compactMap { app in
                guard let name = app.localizedName else { return nil }
                return (name, app.bundleIdentifier ?? "", app.processIdentifier)
            }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            let scanResult = Self.performBackgroundScan(
                eventsDirPath: eventsDirPath,
                runningApps: runningAppsSnapshot,
                watchAG: watchAG,
                customName: customName,
                customURL: customURL
            )
            DispatchQueue.main.async { [weak self] in
                self?.applyScanResult(scanResult)
            }
        }
    }

    private struct ScanSnapshot {
        let items: [AgentItem]
        let cpuText: String
    }

    private nonisolated static func performBackgroundScan(
        eventsDirPath: String,
        runningApps: [(name: String, bundleId: String, pid: Int32)],
        watchAG: Bool,
        customName: String,
        customURL: String
    ) -> ScanSnapshot {
        let now = Date()
        var items: [AgentItem] = []

        // 1. Hook / Event JSON files in ~/.huixin-agent-notch/events/
        let fm = FileManager.default
        if let files = try? fm.contentsOfDirectory(atPath: eventsDirPath) {
            for fname in files where fname.hasSuffix(".json") {
                let fullPath = (eventsDirPath as NSString).appendingPathComponent(fname)
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: fullPath)),
                      let payload = try? JSONDecoder().decode(HookEventPayload.self, from: data) else {
                    continue
                }
                let attrs = try? fm.attributesOfItem(atPath: fullPath)
                let modDate = (attrs?[.modificationDate] as? Date) ?? now
                let age = now.timeIntervalSince(modDate)
                let st = AgentState(rawValue: payload.state.lowercased()) ?? .waiting
                if age > 1800 && st != .waiting { continue }

                let itemId = "evt-\(payload.id ?? fname)"
                items.append(AgentItem(
                    id: itemId,
                    name: payload.agent,
                    role: "钩子实时推送",
                    state: st,
                    detail: payload.detail ?? payload.title ?? st.label,
                    iconSymbol: iconForAgent(payload.agent, state: st),
                    bundleId: payload.bundleId,
                    pid: nil,
                    cpuPercent: 0,
                    isEvent: true,
                    eventFile: fullPath,
                    openURL: payload.openURL,
                    updatedAt: modDate
                ))
            }
        }

        // 2. Process snapshot
        let psOut = ShellHelper.run("/bin/ps", args: ["-axo", "pid=,%cpu=,comm=,args="])
        struct ProcInfo {
            let pid: Int32
            let cpu: Double
            let comm: String
            let args: String
        }
        var procs: [ProcInfo] = []
        var totalCpu: Double = 0
        for line in psOut.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let parts = trimmed.split(maxSplits: 3, omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
            guard parts.count >= 3,
                  let pid = Int32(parts[0]),
                  let cpu = Double(parts[1]) else { continue }
            let comm = String(parts[2])
            let args = parts.count >= 4 ? String(parts[3]) : comm
            totalCpu += cpu
            procs.append(ProcInfo(pid: pid, cpu: cpu, comm: comm, args: args))
        }

        let coreCount = max(1, ProcessInfo.processInfo.activeProcessorCount)
        let normCpu = min(100, Int((totalCpu / Double(coreCount)).rounded()))

        func isRecentlyActive(path: String, within seconds: TimeInterval) -> Bool {
            guard let attrs = try? fm.attributesOfItem(atPath: path),
                  let mdate = attrs[.modificationDate] as? Date else { return false }
            return now.timeIntervalSince(mdate) <= seconds
        }

        let homePath = fm.homeDirectoryForCurrentUser.path

        // 3A. Antigravity (multi-session read-only SQLite + process monitor)
        let agProcs = procs.filter { $0.args.contains("Antigravity.app") || $0.comm.contains("Antigravity") }
        let agApp = runningApps.first { $0.name.localizedCaseInsensitiveContains("Antigravity") }
        let agCpu = agProcs.reduce(0.0) { $0 + $1.cpu }
        let agBundle = agApp?.bundleId.isEmpty == false ? agApp?.bundleId : nil
        let agPid = agApp?.pid ?? agProcs.first?.pid
        let agConvs = watchAG ? readAntigravityConversations(homePath: homePath) : []

        var addedRunningAG = false
        for conv in agConvs where conv.status == "CASCADE_RUN_STATUS_RUNNING" || conv.notFullyIdle {
            addedRunningAG = true
            items.append(AgentItem(
                id: "ag-conv-\(conv.id)",
                name: "Antigravity · \(conv.title)",
                role: "实时对话任务",
                state: .working,
                detail: "正在思考与执行工具 · 点击直达 Antigravity",
                iconSymbol: "sparkles",
                bundleId: agBundle,
                pid: agPid,
                cpuPercent: max(1.0, agCpu / Double(max(1, agConvs.count))),
                isEvent: false,
                eventFile: nil,
                openURL: nil,
                updatedAt: now
            ))
        }
        if !addedRunningAG && (agApp != nil || !agProcs.isEmpty) {
            let lastTitle = agConvs.first?.title ?? "工作台在线"
            items.append(AgentItem(
                id: "app-antigravity",
                name: "Antigravity",
                role: "AI 智能体工作台",
                state: agCpu >= 8.0 ? .working : .standby,
                detail: agCpu >= 8.0 ? String(format: "正在处理任务 · CPU %.1f%%", agCpu) : "在线待命 · 最近：\(lastTitle)",
                iconSymbol: "sparkles",
                bundleId: agBundle,
                pid: agPid,
                cpuPercent: agCpu,
                isEvent: false,
                eventFile: nil,
                openURL: nil,
                updatedAt: now
            ))
        }

        // 3B. Codex
        let codexProcs = procs.filter {
            let low = $0.args.lowercased()
            return (low.contains("/codex") || low.contains("codex.app") || low.hasPrefix("codex "))
                && !low.contains("huixinagentnotch")
        }
        let codexApp = runningApps.first { $0.name.localizedCaseInsensitiveContains("Codex") }
        let codexRecent = isRecentlyActive(path: "\(homePath)/.codex", within: 20)
        if codexApp != nil || !codexProcs.isEmpty || codexRecent {
            let cpu = codexProcs.reduce(0.0) { $0 + $1.cpu }
            let active = cpu >= 3.0 || codexRecent
            items.append(AgentItem(
                id: "app-codex",
                name: "Codex",
                role: "代码与交付智能体",
                state: active ? .working : .standby,
                detail: active ? String(format: "正在后台执行任务 · CPU %.1f%%", cpu) : "在线待命 · 点击切换",
                iconSymbol: "chevron.left.forwardslash.chevron.right",
                bundleId: codexApp?.bundleId.isEmpty == false ? codexApp?.bundleId : nil,
                pid: codexApp?.pid ?? codexProcs.first?.pid,
                cpuPercent: cpu,
                isEvent: false,
                eventFile: nil,
                openURL: nil,
                updatedAt: now
            ))
        }

        // 3C. Claude Code
        let claudeProcs = procs.filter {
            let low = $0.args.lowercased()
            return (low.contains("claude-code") || low.contains("/claude ") || low.hasSuffix("/claude") || low == "claude")
                && !low.contains("huixinagentnotch")
        }
        let claudeApp = runningApps.first { $0.name.localizedCaseInsensitiveContains("Claude") }
        if claudeApp != nil || !claudeProcs.isEmpty {
            let cpu = claudeProcs.reduce(0.0) { $0 + $1.cpu }
            let active = cpu >= 2.5
            items.append(AgentItem(
                id: "app-claude",
                name: "Claude Code",
                role: "终端研发助手",
                state: active ? .working : .standby,
                detail: active ? String(format: "终端会话活跃 · CPU %.1f%%", cpu) : "已就绪 · 支持钩子秒推审批",
                iconSymbol: "terminal.fill",
                bundleId: claudeApp?.bundleId.isEmpty == false ? claudeApp?.bundleId : "com.apple.Terminal",
                pid: claudeApp?.pid ?? claudeProcs.first?.pid,
                cpuPercent: cpu,
                isEvent: false,
                eventFile: nil,
                openURL: nil,
                updatedAt: now
            ))
        }

        // 3D. Cursor / Windsurf / WorkBuddy
        for (appKey, roleLabel, sym) in [
            ("Cursor", "AI 代码编辑器", "cursorarrow.rays"),
            ("Windsurf", "AI 代码编辑器", "wind"),
            ("WorkBuddy", "桌面技能中枢", "cpu.fill")
        ] {
            if let found = runningApps.first(where: { $0.name.localizedCaseInsensitiveContains(appKey) }) {
                let cpu = procs.filter { $0.args.contains("\(appKey).app") }.reduce(0.0) { $0 + $1.cpu }
                items.append(AgentItem(
                    id: "app-\(appKey.lowercased())",
                    name: found.name,
                    role: roleLabel,
                    state: cpu >= 7.0 ? .working : .standby,
                    detail: cpu >= 7.0 ? String(format: "正在处理任务 · CPU %.1f%%", cpu) : "在线待命 · 点击直达",
                    iconSymbol: sym,
                    bundleId: found.bundleId.isEmpty ? nil : found.bundleId,
                    pid: found.pid,
                    cpuPercent: cpu,
                    isEvent: false,
                    eventFile: nil,
                    openURL: nil,
                    updatedAt: now
                ))
            }
        }

        // 3E. Heavy background workers (FFmpeg / Blender / MLX Whisper / Python render)
        let heavyWorkers = procs.filter { p in
            let low = p.args.lowercased()
            let isRender = low.contains("ffmpeg") || low.contains("blender") || low.contains("mlx_whisper")
                || (low.contains("python") && (low.contains("render") || low.contains("train")))
            return isRender && p.cpu >= 4.0
        }
        if !heavyWorkers.isEmpty {
            let sumCpu = heavyWorkers.reduce(0.0) { $0 + $1.cpu }
            let primary = heavyWorkers.max(by: { $0.cpu < $1.cpu })!
            let label = primary.args.lowercased().contains("ffmpeg") ? "FFmpeg 视频压制"
                : primary.args.lowercased().contains("blender") ? "Blender 3D 渲染"
                : primary.args.lowercased().contains("whisper") ? "Whisper 语音转写"
                : "Python 算力任务"
            items.append(AgentItem(
                id: "worker-heavy",
                name: label,
                role: "重算力后台任务",
                state: .working,
                detail: String(format: "%d 个活跃进程 · 合计 CPU %.0f%%", heavyWorkers.count, sumCpu),
                iconSymbol: "film.stack.fill",
                bundleId: nil,
                pid: primary.pid,
                cpuPercent: sumCpu,
                isEvent: false,
                eventFile: nil,
                openURL: nil,
                updatedAt: now
            ))
        }

        // 3F. Optional user-configured local web workspace from config.json
        if !customName.isEmpty && !customURL.isEmpty {
            items.append(AgentItem(
                id: "custom-service",
                name: customName,
                role: "自定义快捷入口",
                state: .standby,
                detail: "点击打开 \(customURL)",
                iconSymbol: "globe",
                bundleId: nil,
                pid: nil,
                cpuPercent: 0,
                isEvent: false,
                eventFile: nil,
                openURL: customURL,
                updatedAt: now
            ))
        }

        items.sort { a, b in
            if a.state.sortOrder != b.state.sortOrder { return a.state.sortOrder < b.state.sortOrder }
            if a.isEvent != b.isEvent { return a.isEvent && !b.isEvent }
            if abs(a.cpuPercent - b.cpuPercent) > 0.5 { return a.cpuPercent > b.cpuPercent }
            return a.name < b.name
        }

        return ScanSnapshot(items: items, cpuText: "CPU \(normCpu)%")
    }

    private struct AGConversationRow {
        let id: String
        let title: String
        let status: String
        let notFullyIdle: Bool
    }

    private nonisolated static func readAntigravityConversations(homePath: String) -> [AGConversationRow] {
        let dbPath = "\(homePath)/.gemini/antigravity/conversation_summaries.db"
        guard FileManager.default.fileExists(atPath: dbPath) else { return [] }
        var db: OpaquePointer?
        let uri = "file:\(dbPath)?mode=ro&immutable=0"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK,
              let handle = db else {
            if let db { sqlite3_close(db) }
            return []
        }
        defer { sqlite3_close(handle) }
        sqlite3_busy_timeout(handle, 300)

        let sql = """
        SELECT conversation_id, COALESCE(title, '未命名会话'), COALESCE(status, ''), COALESCE(not_fully_idle, 0)
        FROM conversation_summaries
        WHERE (parent_conversation_id IS NULL OR parent_conversation_id = '')
          AND COALESCE(killed, 0) = 0
        ORDER BY last_modified_time DESC
        LIMIT 8
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK,
              let statement = stmt else { return [] }
        defer { sqlite3_finalize(statement) }

        var rows: [AGConversationRow] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let cid = sqlite3_column_text(statement, 0).map { String(cString: $0) } ?? ""
            var title = sqlite3_column_text(statement, 1).map { String(cString: $0) } ?? "未命名会话"
            if title.count > 22 { title = String(title.prefix(21)) + "…" }
            let status = sqlite3_column_text(statement, 2).map { String(cString: $0) } ?? ""
            let nfi = sqlite3_column_int(statement, 3) != 0
            if !cid.isEmpty {
                rows.append(AGConversationRow(id: cid, title: title, status: status, notFullyIdle: nfi))
            }
        }
        return rows
    }

    private nonisolated static func didAntigravityAskQuestion(convId: String, homePath: String) -> Bool {
        let logPath = "\(homePath)/.gemini/antigravity/brain/\(convId)/.system_generated/logs/transcript.jsonl"
        guard let fh = FileHandle(forReadingAtPath: logPath) else { return false }
        defer { try? fh.close() }
        let fileSize = fh.seekToEndOfFile()
        let readLen: UInt64 = min(fileSize, 6144)
        fh.seek(toFileOffset: fileSize - readLen)
        let tail = String(data: fh.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return tail.contains("ask_question") && !tail.suffix(1200).contains("\"source\":\"USER\"")
    }

    private nonisolated static func iconForAgent(_ name: String, state: AgentState) -> String {
        if state == .waiting { return "hand.raised.fill" }
        if state == .done { return "checkmark.seal.fill" }
        let low = name.lowercased()
        if low.contains("claude") { return "terminal.fill" }
        if low.contains("codex") { return "chevron.left.forwardslash.chevron.right" }
        if low.contains("anti") { return "sparkles" }
        if low.contains("video") || low.contains("ffmpeg") { return "film.fill" }
        return "bolt.circle.fill"
    }

    private func applyScanResult(_ snapshot: ScanSnapshot) {
        let now = Date()

        for item in snapshot.items where item.isEvent {
            let key = "\(item.id)-\(item.state.rawValue)-\(Int(item.updatedAt.timeIntervalSince1970))"
            if !seenEventKeys.contains(key) {
                seenEventKeys.insert(key)
                if item.state == .waiting || item.state == .done {
                    presentToast(NotchToast(
                        id: key,
                        agent: item.name,
                        message: item.detail,
                        state: item.state,
                        bundleId: item.bundleId,
                        eventFile: item.eventFile
                    ), playSound: true)
                }
            }
        }

        let homePath = FileManager.default.homeDirectoryForCurrentUser.path
        let currentWorkingMap = Dictionary(
            uniqueKeysWithValues: snapshot.items.filter { $0.state == .working }.map { ($0.id, $0.name) }
        )

        for (wid, startTime) in previousWorkingSince {
            if currentWorkingMap[wid] == nil && now.timeIntervalSince(startTime) >= 4.0 {
                let prevName = previousWorkingNames[wid] ?? "后台任务"
                if wid.hasPrefix("ag-conv-") {
                    let convId = String(wid.dropFirst("ag-conv-".count))
                    let asked = Self.didAntigravityAskQuestion(convId: convId, homePath: homePath)
                    let st: AgentState = asked ? .waiting : .done
                    let msg = asked ? "有选择题等你拍板确认" : "本轮任务已跑完，等你查看 ✓"
                    recentlyFinished[wid] = (prevName, msg, st, now.addingTimeInterval(180))
                    presentToast(NotchToast(
                        id: "ag-finish-\(convId)-\(Int(now.timeIntervalSince1970))",
                        agent: prevName,
                        message: msg,
                        state: st,
                        bundleId: nil,
                        eventFile: nil
                    ), playSound: true)
                } else if wid == "worker-heavy" || wid == "app-codex" || wid == "app-claude" {
                    let msg = "本轮任务已跑完 ✓"
                    recentlyFinished[wid] = (prevName, msg, .done, now.addingTimeInterval(120))
                    presentToast(NotchToast(
                        id: "done-\(wid)-\(Int(now.timeIntervalSince1970))",
                        agent: prevName,
                        message: msg,
                        state: .done,
                        bundleId: nil,
                        eventFile: nil
                    ), playSound: true)
                }
                previousWorkingSince.removeValue(forKey: wid)
                previousWorkingNames.removeValue(forKey: wid)
            }
        }
        for (wid, wname) in currentWorkingMap {
            if previousWorkingSince[wid] == nil { previousWorkingSince[wid] = now }
            previousWorkingNames[wid] = wname
            recentlyFinished.removeValue(forKey: wid)
        }

        recentlyFinished = recentlyFinished.filter { $0.value.until > now }
        var merged = snapshot.items
        for (fid, info) in recentlyFinished {
            if !merged.contains(where: { $0.id == fid }) {
                merged.append(AgentItem(
                    id: fid,
                    name: info.name,
                    role: "刚刚完成",
                    state: info.state,
                    detail: info.detail,
                    iconSymbol: info.state == .waiting ? "hand.raised.fill" : "checkmark.seal.fill",
                    bundleId: nil,
                    pid: nil,
                    cpuPercent: 0,
                    isEvent: true,
                    eventFile: nil,
                    openURL: nil,
                    updatedAt: now
                ))
            }
        }
        merged.sort { a, b in
            if a.state.sortOrder != b.state.sortOrder { return a.state.sortOrder < b.state.sortOrder }
            if a.isEvent != b.isEvent { return a.isEvent && !b.isEvent }
            return a.name < b.name
        }

        self.agents = merged
        self.cpuSummary = snapshot.cpuText
    }

    func presentToast(_ toast: NotchToast, playSound: Bool) {
        toastDismissWork?.cancel()
        self.activeToast = toast
        if mode == .compact {
            withAnimation(.spring(response: 0.36, dampingFraction: 0.80)) {
                mode = .toast
            }
        }
        if playSound && soundEnabled {
            let soundName = toast.state == .waiting ? "Glass" : "Pop"
            NSSound(named: NSSound.Name(soundName))?.play()
        }
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.activeToast?.id == toast.id {
                    self.activeToast = nil
                    if self.mode == .toast {
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                            self.mode = .compact
                        }
                    }
                }
            }
        }
        toastDismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 6.0, execute: work)
    }

    func triggerDemoAlert() {
        let demos: [(String, AgentState, String)] = [
            ("Claude Code", .waiting, "请求执行 git push origin main · 等待确认"),
            ("FFmpeg 渲染任务", .done, "60fps 成片已渲染完成 · 耗时 42 秒"),
            ("Antigravity", .waiting, "有 2 项架构选型等待你确认")
        ]
        let demo = demos[lastDemoIndex % demos.count]
        lastDemoIndex += 1
        let demoFile = eventsDir.appendingPathComponent("demo-alert.json")
        let payload = HookEventPayload(
            id: "demo-alert",
            agent: demo.0,
            state: demo.1.rawValue,
            title: demo.0,
            detail: demo.2,
            bundleId: nil,
            openURL: nil,
            timestamp: Date().timeIntervalSince1970
        )
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: demoFile)
        }
        isPinned = false
        withAnimation(.spring(response: 0.36, dampingFraction: 0.80)) {
            mode = .toast
        }
        presentToast(NotchToast(
            id: "demo-\(Date().timeIntervalSince1970)",
            agent: demo.0,
            message: demo.2,
            state: demo.1,
            bundleId: nil,
            eventFile: demoFile.path
        ), playSound: true)
        triggerScan()
    }

    func dismissEvent(_ item: AgentItem) {
        if let f = item.eventFile { try? FileManager.default.removeItem(atPath: f) }
        recentlyFinished.removeValue(forKey: item.id)
        if activeToast?.eventFile == item.eventFile { activeToast = nil }
        agents.removeAll { $0.id == item.id }
        NSSound(named: NSSound.Name("Tink"))?.play()
        if item.id.hasPrefix("ag-conv-") {
            if let app = NSWorkspace.shared.runningApplications.first(where: { ($0.localizedName ?? "").localizedCaseInsensitiveContains("Antigravity") }) {
                app.activate()
            }
        }
    }

    func activateAgent(_ item: AgentItem) {
        if let urlStr = item.openURL, let url = URL(string: urlStr) {
            NSWorkspace.shared.open(url)
            return
        }
        if let pid = item.pid, let app = NSRunningApplication(processIdentifier: pid) {
            app.activate()
            return
        }
        if let bid = item.bundleId,
           let app = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first {
            app.activate()
            return
        }
        if let app = NSWorkspace.shared.runningApplications.first(where: {
            ($0.localizedName ?? "").localizedCaseInsensitiveContains(item.name)
        }) {
            app.activate()
        } else {
            showFeedback("已定位任务：\(item.name)")
        }
    }

    func copyClaudeHookConfig() {
        let snippet = """
        {
          "hooks": {
            "Notification": [
              {
                "hooks": [
                  {
                    "type": "command",
                    "command": "$HOME/.huixin-agent-notch/notify.sh 'Claude Code' waiting '等待你确认授权' claude-code"
                  }
                ]
              }
            ],
            "Stop": [
              {
                "hooks": [
                  {
                    "type": "command",
                    "command": "$HOME/.huixin-agent-notch/notify.sh 'Claude Code' done '本轮任务已完成' claude-code"
                  }
                ]
              }
            ]
          }
        }
        """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(snippet, forType: .string)
        NSSound(named: NSSound.Name("Pop"))?.play()
        showFeedback("已复制 Claude Code 钩子配置，粘贴到 ~/.claude/settings.json 即可联动")
    }

    func openConfigFolder() {
        NSWorkspace.shared.open(NotchUserConfig.configDir)
    }

    func openEventsFolder() {
        NSWorkspace.shared.open(baseDir)
    }

    func showFeedback(_ text: String) {
        withAnimation(.easeOut(duration: 0.2)) { feedbackBanner = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) { [weak self] in
            if self?.feedbackBanner == text {
                withAnimation(.easeOut(duration: 0.25)) { self?.feedbackBanner = nil }
            }
        }
    }
}

// MARK: - Concave Dynamic Island Shape

struct DynamicNotchShape: Shape {
    var topCornerRadius: CGFloat
    var bottomCornerRadius: CGFloat
    var hasHardwareNotch: Bool

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topCornerRadius, bottomCornerRadius) }
        set {
            topCornerRadius = newValue.first
            bottomCornerRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        if !hasHardwareNotch {
            return Path(roundedRect: rect, cornerRadius: bottomCornerRadius, style: .continuous)
        }
        let tr = min(topCornerRadius, rect.height / 2, rect.width / 6)
        let br = min(bottomCornerRadius, rect.height / 2, rect.width / 4)

        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.minX + tr, y: rect.minY + tr), control: CGPoint(x: rect.minX + tr, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + tr, y: rect.maxY - br))
        p.addQuadCurve(to: CGPoint(x: rect.minX + tr + br, y: rect.maxY), control: CGPoint(x: rect.minX + tr, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - tr - br, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - tr, y: rect.maxY - br), control: CGPoint(x: rect.maxX - tr, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY + tr))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: rect.maxX - tr, y: rect.minY))
        p.closeSubpath()
        return p
    }
}

struct ActivityWaveBars: View {
    let phase: CGFloat
    let color: Color
    let active: Bool

    var body: some View {
        HStack(spacing: 2.2) {
            ForEach(0..<4, id: \.self) { idx in
                let raw = active ? (0.35 + 0.65 * abs(sin(Double(phase) + Double(idx) * 0.95))) : 0.25
                Capsule()
                    .fill(color)
                    .frame(width: 2.6, height: max(4, CGFloat(raw) * 13))
            }
        }
        .frame(height: 14, alignment: .center)
    }
}

struct NotchIslandView: View {
    @ObservedObject var store: NotchStore
    let onCollapseRequest: () -> Void

    private var islandWidth: CGFloat {
        switch store.mode {
        case .compact: return store.hasHardwareNotch ? (store.notchWidth + 106) : 236
        case .toast: return 396
        case .expanded: return 468
        }
    }

    private var islandHeight: CGFloat {
        switch store.mode {
        case .compact: return max(32, store.notchHeight)
        case .toast: return max(32, store.notchHeight) + 50
        case .expanded: return 364
        }
    }

    private var topWingRadius: CGFloat { store.mode == .compact ? 9 : 14 }
    private var bottomRadius: CGFloat {
        switch store.mode {
        case .compact: return 14
        case .toast: return 20
        case .expanded: return 26
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear

            ZStack(alignment: .top) {
                DynamicNotchShape(topCornerRadius: topWingRadius, bottomCornerRadius: bottomRadius, hasHardwareNotch: store.hasHardwareNotch)
                    .fill(Color.black)
                    .overlay(
                        DynamicNotchShape(topCornerRadius: topWingRadius, bottomCornerRadius: bottomRadius, hasHardwareNotch: store.hasHardwareNotch)
                            .stroke(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(store.mode == .compact ? 0.06 : 0.14),
                                        store.headlineState.color.opacity(store.mode == .compact ? 0.22 : 0.34),
                                        Color.white.opacity(0.06)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: store.mode == .compact ? 0.7 : 1.0
                            )
                    )
                    .shadow(
                        color: Color.black.opacity(store.mode == .compact ? 0.28 : 0.58),
                        radius: store.mode == .compact ? 6 : 22,
                        x: 0,
                        y: store.mode == .compact ? 2 : 10
                    )

                VStack(spacing: 0) {
                    topBezelRow.frame(height: max(32, store.notchHeight))
                    if store.mode == .toast, let toast = store.activeToast {
                        toastContent(toast).transition(.opacity.combined(with: .move(edge: .top)))
                    } else if store.mode == .expanded {
                        expandedContent.transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                    }
                }
                .padding(.horizontal, store.hasHardwareNotch ? topWingRadius : 4)
            }
            .frame(width: islandWidth, height: islandHeight, alignment: .top)
            .padding(.top, store.hasHardwareNotch ? 0 : 6)
            .animation(.spring(response: 0.34, dampingFraction: 0.82), value: store.mode)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .preferredColorScheme(.dark)
    }

    private var topBezelRow: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Circle()
                    .fill(store.headlineState.color)
                    .frame(width: 7.5, height: 7.5)
                    .shadow(color: store.headlineState.color.opacity(0.85), radius: 4)
                if store.mode == .expanded {
                    Text(store.config.brandTitle)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(.white.opacity(0.92))
                        .lineLimit(1)
                } else {
                    Text("\(max(1, store.onlineCount))")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundColor(.white.opacity(0.88))
                }
            }
            .padding(.leading, store.mode == .compact ? 11 : 14)
            .frame(maxWidth: .infinity, alignment: .leading)

            if store.hasHardwareNotch {
                Color.clear.frame(width: store.notchWidth + 4)
            }

            HStack(spacing: 6) {
                if store.mode == .expanded {
                    Text(store.cpuSummary)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundColor(.white.opacity(0.62))
                    Button(action: { store.soundEnabled.toggle() }) {
                        Image(systemName: store.soundEnabled ? "bell.fill" : "bell.slash.fill")
                            .font(.system(size: 10.5))
                            .foregroundColor(store.soundEnabled ? Color(red: 0.98, green: 0.78, blue: 0.36) : .white.opacity(0.35))
                    }.buttonStyle(.plain)
                    Button(action: { store.isPinned.toggle() }) {
                        Image(systemName: store.isPinned ? "pin.fill" : "pin")
                            .font(.system(size: 10.5))
                            .foregroundColor(store.isPinned ? Color(red: 0.95, green: 0.36, blue: 0.32) : .white.opacity(0.55))
                    }.buttonStyle(.plain)
                } else {
                    if store.waitingCount > 0 {
                        Image(systemName: "bell.badge.fill")
                            .font(.system(size: 11.5))
                            .foregroundColor(AgentState.waiting.color)
                    } else if store.workingCount > 0 {
                        ActivityWaveBars(phase: store.wavePhase, color: AgentState.working.color, active: true)
                    } else {
                        Text("AI")
                            .font(.system(size: 9.5, weight: .heavy, design: .rounded))
                            .foregroundColor(Color(red: 0.96, green: 0.74, blue: 0.36).opacity(0.85))
                    }
                }
            }
            .padding(.trailing, store.mode == .compact ? 11 : 14)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func toastContent(_ toast: NotchToast) -> some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(toast.state.color.opacity(0.22)).frame(width: 28, height: 28)
                Image(systemName: toast.state == .waiting ? "hand.raised.fill" : "checkmark.seal.fill")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundColor(toast.state.color)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(toast.agent).font(.system(size: 12, weight: .bold)).foregroundColor(.white)
                Text(toast.message).font(.system(size: 11)).foregroundColor(.white.opacity(0.78)).lineLimit(1)
            }
            Spacer(minLength: 4)
            Button(action: {
                withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) { store.mode = .expanded }
            }) {
                Text("展开处理")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(toast.state.color))
            }.buttonStyle(.plain)
        }
        .padding(.horizontal, 14).padding(.top, 4).padding(.bottom, 10)
    }

    private var expandedContent: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                metricPill(title: "运行中", count: store.workingCount, color: AgentState.working.color)
                metricPill(title: "待确认", count: store.waitingCount, color: AgentState.waiting.color)
                metricPill(title: "在线工具", count: store.onlineCount, color: Color.white.opacity(0.75))
                Spacer()
                Button(action: { store.triggerScan() }) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.white.opacity(0.68))
                        .padding(6)
                        .background(Circle().fill(Color.white.opacity(0.08)))
                }.buttonStyle(.plain)
            }
            .padding(.horizontal, 14).padding(.top, 6)

            if let banner = store.feedbackBanner {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 11)).foregroundColor(Color(red: 0.28, green: 0.88, blue: 0.56))
                    Text(banner).font(.system(size: 10.5)).foregroundColor(.white.opacity(0.92)).lineLimit(2)
                    Spacer()
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(red: 0.14, green: 0.34, blue: 0.24).opacity(0.75)))
                .padding(.horizontal, 14)
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 7) {
                    if store.agents.isEmpty {
                        Text("暂未检测到运行中的 AI 智能体")
                            .font(.system(size: 12)).foregroundColor(.white.opacity(0.5))
                            .frame(maxWidth: .infinity).padding(.vertical, 42)
                    } else {
                        ForEach(store.agents) { item in agentRow(item) }
                    }
                }
                .padding(.horizontal, 14)
            }
            .frame(maxHeight: 222)

            HStack(spacing: 8) {
                dockButton(icon: "bell.badge.waveform.fill", title: "测试审批提醒", tint: Color(red: 0.98, green: 0.66, blue: 0.18)) {
                    store.triggerDemoAlert()
                }
                dockButton(icon: "link", title: "复制钩子", tint: Color(red: 0.42, green: 0.78, blue: 1.0)) {
                    store.copyClaudeHookConfig()
                }
                dockButton(icon: "gearshape.fill", title: "配置目录", tint: Color.white.opacity(0.75)) {
                    store.openConfigFolder()
                }
                Spacer(minLength: 0)
                Button(action: { store.isPinned = false; onCollapseRequest() }) {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white.opacity(0.65))
                        .frame(width: 28, height: 26)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.08)))
                }.buttonStyle(.plain)
            }
            .padding(.horizontal, 14).padding(.bottom, 12)
        }
    }

    private func metricPill(title: String, count: Int, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(title).font(.system(size: 10.5, weight: .medium)).foregroundColor(.white.opacity(0.65))
            Text("\(count)").font(.system(size: 11, weight: .bold, design: .rounded)).foregroundColor(.white)
        }
        .padding(.horizontal, 9).padding(.vertical, 4.5)
        .background(Capsule().fill(Color.white.opacity(0.07)).overlay(Capsule().strokeBorder(color.opacity(count > 0 ? 0.35 : 0.12), lineWidth: 0.8)))
    }

    private func agentRow(_ item: AgentItem) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(item.state.color.opacity(0.16)).frame(width: 32, height: 32)
                Image(systemName: item.iconSymbol).font(.system(size: 13.5, weight: .semibold)).foregroundColor(item.state.color)
            }
            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 6) {
                    Text(item.name).font(.system(size: 12.5, weight: .semibold)).foregroundColor(.white).lineLimit(1)
                    Text(item.state.label)
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(item.state == .standby ? .white.opacity(0.68) : .black)
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .background(Capsule().fill(item.state == .standby ? Color.white.opacity(0.14) : item.state.color))
                }
                Text(item.detail).font(.system(size: 10.8)).foregroundColor(.white.opacity(0.64)).lineLimit(1)
            }
            Spacer(minLength: 4)
            if item.isEvent {
                Button(action: { store.dismissEvent(item) }) {
                    Text("已阅").font(.system(size: 10.5, weight: .semibold)).foregroundColor(.white)
                        .padding(.horizontal, 9).padding(.vertical, 5).background(Capsule().fill(Color.white.opacity(0.14)))
                }.buttonStyle(.plain)
            } else {
                Button(action: { store.activateAgent(item) }) {
                    HStack(spacing: 3) {
                        Text("直达").font(.system(size: 10.5, weight: .semibold))
                        Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .bold))
                    }
                    .foregroundColor(.white.opacity(0.86))
                    .padding(.horizontal, 9).padding(.vertical, 5).background(Capsule().fill(Color.white.opacity(0.11)))
                }.buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(item.state == .waiting ? 0.11 : 0.055))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(item.state == .waiting ? AgentState.waiting.color.opacity(0.45) : Color.white.opacity(0.08), lineWidth: 0.9))
        )
        .contentShape(Rectangle())
        .onTapGesture {
            if item.isEvent { store.dismissEvent(item) } else { store.activateAgent(item) }
        }
    }

    private func dockButton(icon: String, title: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 10.5, weight: .semibold)).foregroundColor(tint)
                Text(title).font(.system(size: 10.8, weight: .medium)).foregroundColor(.white.opacity(0.88))
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.08)).overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.7)))
        }.buttonStyle(.plain)
    }
}

final class NotchPanel: NSPanel {
    init(frame: NSRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 3)
        self.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        self.hidesOnDeactivate = false
        self.ignoresMouseEvents = true
        self.appearance = NSAppearance(named: .darkAqua)
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var panel: NotchPanel!
    private var store: NotchStore!
    private var statusItem: NSStatusItem!
    private var hoverTimer: Timer?
    private var hoverEnterAt: Date?
    private var hoverExitAt: Date?
    private let panelMaxWidth: CGFloat = 500
    private let panelMaxHeight: CGFloat = 390

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        if let icnsPath = Bundle.main.path(forResource: "AppIcon", ofType: "icns"),
           let icon = NSImage(contentsOfFile: icnsPath) {
            NSApp.applicationIconImage = icon
        }
        store = NotchStore()
        setupPanel()
        setupStatusBar()
        startHoverTracker()

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.repositionPanel() }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.store.presentToast(NotchToast(
                id: "boot-hello",
                agent: "汇芯灵动岛已上线",
                message: "悬停顶栏刘海即可查看全部 AI 智能体状态",
                state: .done,
                bundleId: nil,
                eventFile: nil
            ), playSound: false)
        }
    }

    private func setupPanel() {
        let rect = computePanelRect()
        panel = NotchPanel(frame: rect)
        let rootView = NotchIslandView(store: store) { [weak self] in
            guard let self else { return }
            self.hoverEnterAt = nil
            withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) { self.store.mode = .compact }
            self.panel.ignoresMouseEvents = true
        }
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: rect.size)
        hosting.autoresizingMask = [.width, .height]
        hosting.appearance = NSAppearance(named: .darkAqua)
        panel.contentView = hosting
        panel.orderFrontRegardless()
    }

    private func computePanelRect() -> NSRect {
        store.refreshScreenGeometry()
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            return NSRect(x: 400, y: 600, width: panelMaxWidth, height: panelMaxHeight)
        }
        let centerX: CGFloat
        if let auxL = screen.auxiliaryTopLeftArea, let auxR = screen.auxiliaryTopRightArea {
            centerX = (auxL.maxX + auxR.minX) / 2.0
        } else {
            centerX = screen.frame.midX
        }
        return NSRect(x: round(centerX - panelMaxWidth / 2.0), y: screen.frame.maxY - panelMaxHeight, width: panelMaxWidth, height: panelMaxHeight)
    }

    private func repositionPanel() { panel.setFrame(computePanelRect(), display: true) }

    private func currentActiveScreenRect() -> NSRect {
        let pf = panel.frame
        let w: CGFloat
        let h: CGFloat
        switch store.mode {
        case .compact:
            w = store.hasHardwareNotch ? (store.notchWidth + 112) : 244
            h = max(34, store.notchHeight + 4)
        case .toast:
            w = 408
            h = max(34, store.notchHeight) + 56
        case .expanded:
            w = 482
            h = 376
        }
        return NSRect(x: pf.midX - w / 2.0, y: pf.maxY - h - (store.hasHardwareNotch ? 0 : 6), width: w, height: h)
    }

    private func startHoverTracker() {
        hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.075, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.checkMouseHover() }
        }
    }

    private func checkMouseHover() {
        let mouse = NSEvent.mouseLocation
        let hitRect = currentActiveScreenRect()
        let generousRect = store.mode == .expanded ? hitRect.insetBy(dx: -18, dy: -18) : hitRect
        let inside = generousRect.contains(mouse)
        let now = Date()

        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }

        if inside {
            hoverExitAt = nil
            if store.mode != .expanded {
                if hoverEnterAt == nil { hoverEnterAt = now }
                if now.timeIntervalSince(hoverEnterAt!) >= 0.14 {
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) { store.mode = .expanded }
                    store.triggerScan()
                }
            }
        } else {
            hoverEnterAt = nil
            if store.mode == .expanded && !store.isPinned {
                if hoverExitAt == nil { hoverExitAt = now }
                if now.timeIntervalSince(hoverExitAt!) >= 0.28 {
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.85)) {
                        store.mode = (store.activeToast != nil) ? .toast : .compact
                    }
                    hoverExitAt = nil
                }
            }
        }
    }

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let btn = statusItem.button {
            let img = NSImage(systemSymbolName: "rectangle.topthird.inset.filled", accessibilityDescription: "汇芯灵动岛")
            img?.isTemplate = true
            btn.image = img
            btn.toolTip = "汇芯灵动岛 · AI 监工条"
        }
        let menu = NSMenu()
        menu.addItem(withTitle: "展开 / 收起灵动岛", action: #selector(toggleIsland), keyEquivalent: "i").target = self
        menu.addItem(withTitle: "触发测试审批提醒", action: #selector(menuDemoAlert), keyEquivalent: "d").target = self
        menu.addItem(withTitle: "复制 Claude Code 钩子配置", action: #selector(menuCopyHook), keyEquivalent: "").target = self
        menu.addItem(withTitle: "固定展开 / 取消固定", action: #selector(menuTogglePin), keyEquivalent: "").target = self
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "打开事件目录", action: #selector(menuOpenDir), keyEquivalent: "").target = self
        menu.addItem(withTitle: "关于汇芯灵动岛", action: #selector(menuAbout), keyEquivalent: "").target = self
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "退出汇芯灵动岛", action: #selector(menuQuit), keyEquivalent: "q").target = self
        statusItem.menu = menu
    }

    @objc private func toggleIsland() {
        if store.mode == .expanded {
            store.isPinned = false
            withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) { store.mode = .compact }
        } else {
            store.isPinned = true
            withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) { store.mode = .expanded }
            panel.ignoresMouseEvents = false
            store.triggerScan()
        }
    }

    @objc private func menuDemoAlert() { store.triggerDemoAlert() }
    @objc private func menuCopyHook() { store.copyClaudeHookConfig() }
    @objc private func menuTogglePin() {
        store.isPinned.toggle()
        if store.isPinned {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) { store.mode = .expanded }
            panel.ignoresMouseEvents = false
        }
    }
    @objc private func menuOpenDir() { store.openEventsFolder() }

    @objc private func menuAbout() {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "汇芯灵动岛 · HuixinAgentNotch"
        alert.informativeText = "原生 Swift 打造，贴合 MacBook 物理刘海，实时监工 Claude Code / Codex / Antigravity / Cursor 与后台渲染任务。\n\n灵感致敬：CodeIsland & MioIsland 开源社区\n台州汇芯 · 袁六伟开源出品 (MIT)"
        if let icnsPath = Bundle.main.path(forResource: "AppIcon", ofType: "icns"),
           let icon = NSImage(contentsOfFile: icnsPath) {
            alert.icon = icon
        }
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    @objc private func menuQuit() { NSApp.terminate(nil) }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
