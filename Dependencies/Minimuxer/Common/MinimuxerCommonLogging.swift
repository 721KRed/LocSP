//
//  MinimuxerCommonLogging.swift
//  MinimuxerCommon
//
//  Created by Magesh K on 03/09/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

import Foundation

public enum MinimuxerCommonLogging {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var _isLoggingEnabled: Bool = true
    private nonisolated(unsafe) static var _logHandler: (@Sendable (String) -> Void)?
    private nonisolated(unsafe) static var _nativeLogFilePath: String?

    public static var isLoggingEnabled: Bool {
        lock.withLock { _isLoggingEnabled }
    }

    public static func setLogging(_ enabled: Bool) {
        lock.withLock { _isLoggingEnabled = enabled }
    }

    public static func setLogHandler(_ handler: (@Sendable (String) -> Void)?) {
        lock.withLock { _logHandler = handler }
    }

    public static var nativeLogFilePath: String? {
        lock.withLock { _nativeLogFilePath }
    }

    public static func setNativeLogFilePath(_ path: String?) {
        lock.withLock { _nativeLogFilePath = path }
    }

    public static func emit(level: String, message: String) {
        if !message.isEmpty && message.allSatisfy({ $0 == "\n" || $0 == "\r" }) {
            print(message, terminator: "")
            return
        }
        let line = "\(getTag(level: level))\(message)"
        print(line)
        let handler = lock.withLock { _logHandler }
        handler?(line)
    }
}

private func getFastTimestamp() -> String {
    let now = Date()
    let cal = Calendar.current
    let comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond], from: now)
    let ms = (comps.nanosecond ?? 0) / 1_000_000
    return String(format: "%04d-%02d-%02dT%02d:%02d:%02d.%03d",
                  comps.year ?? 0, comps.month ?? 0, comps.day ?? 0,
                  comps.hour ?? 0, comps.minute ?? 0, comps.second ?? 0,
                  ms)
}

private func getTag(level: String) -> String {
    let timestamp = getFastTimestamp()
    return "\(timestamp) \(level): "
}

func debugLog(_ text: @autoclosure () -> String) {
    MinimuxerCommonLogging.emit(level: "[D]", message: text())
}

func verboseLog(_ text: @autoclosure () -> String) {
    if MinimuxerCommonLogging.isLoggingEnabled {
        MinimuxerCommonLogging.emit(level: "[V]", message: text())
    }
}
