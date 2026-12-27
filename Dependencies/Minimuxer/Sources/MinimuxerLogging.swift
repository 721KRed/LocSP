//
//  MinimuxerLogging.swift
//  Minimuxer
//
//  Created by Magesh K on 22/08/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

import Foundation
internal import MinimuxerCommon
import DeviceGatewayAPI

public enum MinimuxerLogging {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var _isLoggingEnabled: Bool = true

    public static var isLoggingEnabled: Bool {
        lock.withLock { _isLoggingEnabled }
    }

    public static func setLogging(_ enabled: Bool) {
        lock.withLock {
            _isLoggingEnabled = enabled
            MinimuxerCommonLogging.setLogging(enabled)
            DeviceGatewayLogging.setLogging(enabled)
        }
    }

    public static func setLogHandler(_ handler: (@Sendable (String) -> Void)?) {
        MinimuxerCommonLogging.setLogHandler(handler)
    }

    public static func setNativeLogFilePath(_ path: String?) {
        MinimuxerCommonLogging.setNativeLogFilePath(path)
    }
}

func debugLog(_ text: @autoclosure () -> String) {
    MinimuxerCommonLogging.emit(level: "[D]", message: text())
}

func verboseLog(_ text: @autoclosure () -> String) {
    if MinimuxerLogging.isLoggingEnabled {
        MinimuxerCommonLogging.emit(level: "[V]", message: text())
    }
}
