//
//  DeviceGatewayLogging.swift
//  Minimuxer
//
//  Created by Magesh K on 22/08/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

import Foundation
import MinimuxerCommon

public enum DeviceGatewayLogging {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var _isLoggingEnabled: Bool = true

    public static var isLoggingEnabled: Bool {
        lock.withLock { _isLoggingEnabled }
    }

    public static func setLogging(_ enabled: Bool) {
        lock.withLock { _isLoggingEnabled = enabled }
    }
}

public func debugLog(_ text: @autoclosure () -> String) {
    MinimuxerCommonLogging.emit(level: "[D]", message: text())
}

public func verboseLog(_ text: @autoclosure () -> String) {
    if DeviceGatewayLogging.isLoggingEnabled {
        MinimuxerCommonLogging.emit(level: "[V]", message: text())
    }
}
