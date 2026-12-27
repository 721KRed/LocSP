import Foundation
import Minimuxer

struct LocSPDiagnosticSnapshot: Sendable {
    let preferredProtocol: String
    let activeProtocol: String
    let activeServicePort: UInt16
    let hasRemotePairing: Bool
    let hasLockdownPairing: Bool
    let connectionMode: String
    let overridePeerIp: String
    let remoteServerIp: String
    let detectedPeerIp: String?
    let tunnelIfaceIp: String?
    let tunnelPeerIp: String?
    let tunnelPeerReachable: Bool
    let overridePeerReachable: Bool
    let remoteReachable: Bool
    let isDDIMounted: Bool
    let isSimulating: Bool
    let isWalkingRoute: Bool
    let targetCoordinate: String?
    let tcpProbeMatrix: [String]
    let extraContext: [String: String]
}

final class LocSPLogger: @unchecked Sendable {
    static let shared = LocSPLogger()

    enum Level: String {
        case info = "INFO"
        case warn = "WARN"
        case error = "ERROR"
        case debug = "DEBUG"
    }

    private let stateLock = NSLock()
    private let fileQueue = DispatchQueue(label: "com.kred.locsp.logger", qos: .utility)
    private var ringBuffer: [String] = []
    private let maxRingLines = 500
    private let maxSessionBytes: UInt64 = 1_500_000
    private let maxErrorReports = 15
    private var isConfigured = false

    private var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    var logsDirectoryURL: URL {
        documentsURL.appendingPathComponent("Logs", isDirectory: true)
    }

    var sessionLogURL: URL {
        logsDirectoryURL.appendingPathComponent("locsp_session.log")
    }

    var ideviceNativeLogURL: URL {
        logsDirectoryURL.appendingPathComponent("idevice_ffi.log")
    }

    var latestErrorLogURL: URL {
        documentsURL.appendingPathComponent("locsp_last_error.log")
    }

    var latestDiagnosticLogURL: URL {
        documentsURL.appendingPathComponent("locsp_last_diagnostic.log")
    }

    private init() {}

    func setup() {
        let shouldInit = stateLock.withLock { () -> Bool in
            guard !isConfigured else { return false }
            isConfigured = true
            return true
        }
        guard shouldInit else { return }

        try? FileManager.default.createDirectory(at: logsDirectoryURL, withIntermediateDirectories: true)

        // Configure Rust idevice file logger + Swift Minimuxer log sink BEFORE starting Minimuxer
        MinimuxerLogging.setNativeLogFilePath(ideviceNativeLogURL.path)
        MinimuxerLogging.setLogHandler { [weak self] line in
            self?.appendRawLine(line)
        }
        Minimuxer.shared.core.setLogging(true)

        log(.info, category: "App", "=== Avvio sessione LocSP (\(appVersionString()) • iOS \(iosVersionString()) • \(deviceHardwareModel())) ===")
        log(.info, category: "App", "Cartella log: \(logsDirectoryURL.path)")
    }

    func log(_ level: Level, category: String, _ message: String) {
        let line = "\(Self.timestamp()) [\(level.rawValue)] [\(category)] \(message)"
        appendRawLine(line)
    }

    func appendRawLine(_ rawLine: String) {
        let clean = rawLine.trimmingCharacters(in: .newlines)
        guard !clean.isEmpty else { return }

        stateLock.withLock {
            ringBuffer.append(clean)
            if ringBuffer.count > maxRingLines {
                ringBuffer.removeFirst(ringBuffer.count - maxRingLines)
            }
        }

        let sessionURL = sessionLogURL
        let logsDir = logsDirectoryURL
        let maxBytes = maxSessionBytes

        fileQueue.async {
            let fm = FileManager.default
            if !fm.fileExists(atPath: logsDir.path) {
                try? fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
            }

            if let attrs = try? fm.attributesOfItem(atPath: sessionURL.path),
               let size = attrs[.size] as? UInt64,
               size > maxBytes {
                let backup = logsDir.appendingPathComponent("locsp_session_prev.log")
                try? fm.removeItem(at: backup)
                try? fm.moveItem(at: sessionURL, to: backup)
            }

            let lineData = Data((clean + "\n").utf8)
            if fm.fileExists(atPath: sessionURL.path),
               let handle = try? FileHandle(forWritingTo: sessionURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: lineData)
            } else {
                try? lineData.write(to: sessionURL, options: .atomic)
            }
        }
    }

    @discardableResult
    func recordError(
        context: String,
        error: Error,
        snapshot: LocSPDiagnosticSnapshot
    ) -> URL {
        let nsErr = error as NSError
        let errorType = String(reflecting: type(of: error))
        log(.error, category: context, "\(errorType): \(error.localizedDescription) (domain=\(nsErr.domain) code=\(nsErr.code))")

        let report = buildReport(
            title: "LOCSP ERROR REPORT",
            context: context,
            error: error,
            snapshot: snapshot
        )

        let timestampedURL = logsDirectoryURL.appendingPathComponent("locsp_error_\(Self.filenameTimestamp()).log")
        let latestURL = latestErrorLogURL
        let logsDir = logsDirectoryURL
        let limit = maxErrorReports

        try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        if let data = report.data(using: .utf8) {
            try? data.write(to: timestampedURL, options: .atomic)
            try? data.write(to: latestURL, options: .atomic)
        }

        fileQueue.async {
            Self.pruneOldReports(in: logsDir, prefix: "locsp_error_", keep: limit)
        }

        return timestampedURL
    }

    @discardableResult
    func exportDiagnosticSnapshot(
        reason: String,
        snapshot: LocSPDiagnosticSnapshot
    ) -> URL {
        log(.info, category: "Diagnostics", "Esportazione snapshot diagnostico: \(reason)")
        let report = buildReport(
            title: "LOCSP DIAGNOSTIC SNAPSHOT",
            context: reason,
            error: nil,
            snapshot: snapshot
        )

        let timestampedURL = logsDirectoryURL.appendingPathComponent("locsp_diag_\(Self.filenameTimestamp()).log")
        let latestURL = latestDiagnosticLogURL
        let logsDir = logsDirectoryURL
        let limit = maxErrorReports

        try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        if let data = report.data(using: .utf8) {
            try? data.write(to: timestampedURL, options: .atomic)
            try? data.write(to: latestURL, options: .atomic)
        }

        fileQueue.async {
            Self.pruneOldReports(in: logsDir, prefix: "locsp_diag_", keep: limit)
        }

        return timestampedURL
    }

    func listLogFiles() -> [URL] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: logsDirectoryURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return entries
            .filter { $0.pathExtension.lowercased() == "log" }
            .sorted { lhs, rhs in
                let d1 = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let d2 = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return d1 > d2
            }
    }

    func readLog(at url: URL) -> String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? "Impossibile leggere il file di log: \(url.lastPathComponent)"
    }

    func clearAllLogs() {
        stateLock.withLock {
            ringBuffer.removeAll()
        }
        let fm = FileManager.default
        if let entries = try? fm.contentsOfDirectory(at: logsDirectoryURL, includingPropertiesForKeys: nil) {
            for url in entries where url.lastPathComponent != ideviceNativeLogURL.lastPathComponent {
                try? fm.removeItem(at: url)
            }
        }
        try? fm.removeItem(at: latestErrorLogURL)
        try? fm.removeItem(at: latestDiagnosticLogURL)
        log(.info, category: "App", "Log ripuliti dall'utente.")
    }

    // MARK: - Report Builder

    private func buildReport(
        title: String,
        context: String,
        error: Error?,
        snapshot: LocSPDiagnosticSnapshot
    ) -> String {
        var lines: [String] = []
        lines.append("==================================================================")
        lines.append(title)
        lines.append("==================================================================")
        lines.append("Timestamp (Local): \(Self.timestamp())")
        lines.append("Timestamp (UTC):   \(ISO8601DateFormatter().string(from: Date()))")
        lines.append("App:               \(appVersionString())")
        lines.append("iOS:               \(iosVersionString())")
        lines.append("Device Model:      \(deviceHardwareModel())")
        lines.append("Low Power Mode:    \(ProcessInfo.processInfo.isLowPowerModeEnabled)")
        lines.append("Context:           \(context)")

        if let error {
            let nsErr = error as NSError
            lines.append("")
            lines.append("--- ERROR DETAILS ---")
            lines.append("Swift Type:        \(String(reflecting: type(of: error)))")
            lines.append("Description:       \(error.localizedDescription)")
            lines.append("Raw Error:         \(String(describing: error))")
            lines.append("NSError Domain:    \(nsErr.domain)")
            lines.append("NSError Code:      \(nsErr.code)")
            if let underlying = nsErr.userInfo[NSUnderlyingErrorKey] as? Error {
                lines.append("Underlying Error:  \(String(describing: underlying))")
            }
            if !nsErr.userInfo.isEmpty {
                let sanitizedInfo = nsErr.userInfo
                    .map { "\($0.key)=\($0.value)" }
                    .sorted()
                    .joined(separator: "; ")
                lines.append("UserInfo:          \(sanitizedInfo)")
            }
        }

        if !snapshot.extraContext.isEmpty {
            lines.append("")
            lines.append("--- OPERATION CONTEXT ---")
            for key in snapshot.extraContext.keys.sorted() {
                lines.append("\(key): \(snapshot.extraContext[key] ?? "")")
            }
        }

        lines.append("")
        lines.append("--- PAIRING STATE (KEYS ONLY, SECRETS REDACTED) ---")
        lines.append("Preferred Protocol: \(snapshot.preferredProtocol)")
        lines.append("Active Protocol:    \(snapshot.activeProtocol)")
        lines.append("Active ServicePort: \(snapshot.activeServicePort)")
        lines.append("RemotePairing File: \(describePairingFile(named: "PairingFile_RemoteRP.plist", expectedPresent: snapshot.hasRemotePairing))")
        lines.append("Lockdown File:      \(describePairingFile(named: "PairingFile_Lockdown.plist", expectedPresent: snapshot.hasLockdownPairing))")

        lines.append("")
        lines.append("--- NETWORK, CELLULAR & VPN STATE ---")
        let net = Minimuxer.shared.network
        lines.append("NWPath Summary:          \(net.networkSummary)")
        lines.append("isWifiSatisfied:         \(net.isWifiSatisfied)")
        lines.append("isCellularSatisfied:     \(net.isCellularSatisfied)")
        lines.append("isWiredSatisfied:        \(net.isWiredSatisfied)")
        lines.append("isUTunAvailable:         \(net.isUTunAvailable)")
        lines.append("isIKEv2IPSecAvailable:   \(net.isIKEv2IPSecAvailable)")
        lines.append("Connection Mode:         \(snapshot.connectionMode)")
        lines.append("Override Peer IP:        \(snapshot.overridePeerIp.isEmpty ? "<auto>" : snapshot.overridePeerIp)")
        lines.append("Remote Server IP:        \(snapshot.remoteServerIp)")
        lines.append("Detected Peer IP:        \(snapshot.detectedPeerIp ?? "nil")")
        lines.append("Tunnel Iface IP:         \(snapshot.tunnelIfaceIp ?? "nil")")
        lines.append("Tunnel Derived Peer IP:  \(snapshot.tunnelPeerIp ?? "nil") (reachable=\(snapshot.tunnelPeerReachable))")
        lines.append("Override Peer Reachable: \(snapshot.overridePeerReachable)")
        lines.append("Remote Reachable:        \(snapshot.remoteReachable)")

        let ifaces = net.activeInterfaces
        lines.append("Active Local Interfaces (\(ifaces.count)):")
        for iface in ifaces {
            let v6 = iface.ipv6 ?? "-"
            let sub = iface.subnet.isEmpty ? "-" : iface.subnet
            lines.append("  • \(iface.name) [\(iface.type.rawValue)] ipv4=\(iface.ip) mask=\(sub) ipv6=\(v6)")
        }

        lines.append("")
        lines.append("--- DDI & SIMULATION STATE ---")
        lines.append("isDDIMounted:       \(snapshot.isDDIMounted)")
        lines.append("isSimulating:       \(snapshot.isSimulating)")
        lines.append("isWalkingRoute:     \(snapshot.isWalkingRoute)")
        lines.append("Target Coordinate:  \(snapshot.targetCoordinate ?? "none")")
        lines.append("Cached DMG Files:   \(describeCachedDMGFiles())")

        if !snapshot.tcpProbeMatrix.isEmpty {
            lines.append("")
            lines.append("--- TCP PROBE MATRIX (EXACT POSIX ERRNO) ---")
            lines.append(contentsOf: snapshot.tcpProbeMatrix)
        }

        lines.append("")
        lines.append("--- RECENT TIMELINE (APP + MINIMUXER + FFI) ---")
        let recent = stateLock.withLock { Array(ringBuffer.suffix(300)) }
        if recent.isEmpty {
            lines.append("(nessun evento registrato)")
        } else {
            lines.append(contentsOf: recent)
        }

        lines.append("")
        lines.append("--- NATIVE RUST IDEVICE LOG TAIL (idevice_ffi.log) ---")
        lines.append(readTail(of: ideviceNativeLogURL, maxLines: 150))
        lines.append("==================================================================")

        return lines.joined(separator: "\n") + "\n"
    }

    private func describePairingFile(named filename: String, expectedPresent: Bool) -> String {
        let url = documentsURL.appendingPathComponent(filename)
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            return "absent (flag=\(expectedPresent))"
        }
        let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? -1
        if let data = try? Data(contentsOf: url),
           let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] {
            let keys = plist.keys.sorted().joined(separator: ", ")
            return "present (\(size) bytes, keys=[\(keys)])"
        }
        return "present (\(size) bytes, unreadable plist)"
    }

    private func describeCachedDMGFiles() -> String {
        let dmgDir = documentsURL.appendingPathComponent("DMG", isDirectory: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(at: dmgDir, includingPropertiesForKeys: [.fileSizeKey]) else {
            return "none"
        }
        if entries.isEmpty { return "empty" }
        return entries.map { url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return "\(url.lastPathComponent) (\(size) B)"
        }.sorted().joined(separator: ", ")
    }

    private func readTail(of url: URL, maxLines: Int) -> String {
        guard let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty else {
            return "(nessun log nativo Rust disponibile)"
        }
        let redacted = Self.redactSensitiveRustLog(text)
        let allLines = redacted.components(separatedBy: .newlines).filter { !$0.isEmpty }
        return allLines.suffix(maxLines).joined(separator: "\n")
    }

    private static func redactSensitiveRustLog(_ text: String) -> String {
        // Redact multi-line byte arrays printed by Rust debug logging for sensitive pairing keys
        // Matches both `Data([ ... ])` and pretty-printed `Data(\n    [\n        ...\n    ],\n)`
        let sensitiveKeys = ["private_key", "RootPrivateKey", "HostPrivateKey", "EscrowBag"]
        var output = text
        for key in sensitiveKeys {
            let pattern = "\"\(key)\"\\s*:\\s*Data\\(\\s*\\[[\\s\\S]*?\\]\\s*,?\\s*\\)"
            if let regex = try? NSRegularExpression(pattern: pattern, options: []) {
                let range = NSRange(output.startIndex..., in: output)
                output = regex.stringByReplacingMatches(
                    in: output,
                    options: [],
                    range: range,
                    withTemplate: "\"\(key)\": Data([<REDACTED>])"
                )
            }
        }
        return output
    }

    private func appVersionString() -> String {
        let shortVer = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(shortVer) (\(build))"
    }

    private func iosVersionString() -> String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    private func deviceHardwareModel() -> String {
        var sysinfo = utsname()
        uname(&sysinfo)
        return withUnsafePointer(to: &sysinfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                String(cString: $0)
            }
        }
    }

    private static func pruneOldReports(in dir: URL, prefix: String, keep: Int) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let matching = files
            .filter { $0.lastPathComponent.hasPrefix(prefix) }
            .sorted { lhs, rhs in
                let d1 = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let d2 = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return d1 > d2
            }

        if matching.count > keep {
            for old in matching.dropFirst(keep) {
                try? fm.removeItem(at: old)
            }
        }
    }

    private static func timestamp() -> String {
        let now = Date()
        let cal = Calendar.current
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond], from: now)
        let ms = (c.nanosecond ?? 0) / 1_000_000
        return String(format: "%04d-%02d-%02d %02d:%02d:%02d.%03d",
                      c.year ?? 0, c.month ?? 0, c.day ?? 0,
                      c.hour ?? 0, c.minute ?? 0, c.second ?? 0, ms)
    }

    private static func filenameTimestamp() -> String {
        let now = Date()
        let cal = Calendar.current
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: now)
        return String(format: "%04d-%02d-%02d_%02d-%02d-%02d",
                      c.year ?? 0, c.month ?? 0, c.day ?? 0,
                      c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }
}
