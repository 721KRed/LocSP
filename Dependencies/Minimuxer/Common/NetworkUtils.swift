//
//  NetworkUtils.swift
//  MinimuxerCommon
//
//  Created by Magesh K on 23/08/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

import Foundation
import Darwin

public struct TCPProbeResult: Sendable {
    public let reachable: Bool
    public let errnoCode: Int32
    public let errorName: String
    public let elapsedMs: Int

    public init(reachable: Bool, errnoCode: Int32, errorName: String, elapsedMs: Int) {
        self.reachable = reachable
        self.errnoCode = errnoCode
        self.errorName = errorName
        self.elapsedMs = elapsedMs
    }
}

public enum NetworkUtils {
    private static func posixErrorName(_ code: Int32) -> String {
        switch code {
        case 0: return "OK"
        case ECONNREFUSED: return "ECONNREFUSED(\(code))"
        case EHOSTUNREACH: return "EHOSTUNREACH(\(code))"
        case ENETUNREACH: return "ENETUNREACH(\(code))"
        case ETIMEDOUT: return "ETIMEDOUT(\(code))"
        case EHOSTDOWN: return "EHOSTDOWN(\(code))"
        case EACCES: return "EACCES(\(code))"
        case EPERM: return "EPERM(\(code))"
        case EADDRNOTAVAIL: return "EADDRNOTAVAIL(\(code))"
        case ECONNRESET: return "ECONNRESET(\(code))"
        case ENETDOWN: return "ENETDOWN(\(code))"
        default:
            if let cStr = strerror(code) {
                return "\(String(cString: cStr))(\(code))"
            }
            return "errno(\(code))"
        }
    }

    /// Probes whether a TCP port is open on IPv4 or IPv6 and returns detailed POSIX errno diagnostics.
    public static func probeTCP(
        ip: String,
        port: UInt16,
        timeoutMs: Int = MinimuxerConstants.defaultTCPProbeTimeoutMs,
        quiet: Bool = false
    ) -> TCPProbeResult {
        guard !ip.isEmpty else {
            if !quiet { verboseLog("[minimuxer] [net] testTCP empty IP address") }
            return TCPProbeResult(reachable: false, errnoCode: EINVAL, errorName: "empty IP", elapsedMs: 0)
        }
        guard !ip.contains("/") else {
            if !quiet { verboseLog("[minimuxer] [net] testTCP(\(ip):\(port)) invalid IP format (contains subnet/CIDR slash)") }
            return TCPProbeResult(reachable: false, errnoCode: EINVAL, errorName: "CIDR slash", elapsedMs: 0)
        }

        let startTime = CFAbsoluteTimeGetCurrent()
        let isIPv6 = ip.contains(":")
        var addr4 = sockaddr_in()
        var addr6 = sockaddr_in6()

        if isIPv6 {
            var cleanIp = ip
            if let scopeRange = cleanIp.range(of: "%") {
                let scopeToken = String(cleanIp[scopeRange.upperBound...])
                cleanIp = String(cleanIp[..<scopeRange.lowerBound])
                if let numericIdx = UInt32(scopeToken) {
                    addr6.sin6_scope_id = numericIdx
                } else {
                    addr6.sin6_scope_id = if_nametoindex(scopeToken)
                }
            } else if cleanIp.lowercased().hasPrefix("fe80:") {
                let en0Idx = if_nametoindex("en0")
                if en0Idx != 0 {
                    addr6.sin6_scope_id = en0Idx
                } else {
                    let awdl0Idx = if_nametoindex("awdl0")
                    addr6.sin6_scope_id = awdl0Idx != 0 ? awdl0Idx : if_nametoindex("lo0")
                }
            }

            guard inet_pton(AF_INET6, cleanIp, &addr6.sin6_addr) == 1 else {
                if !quiet { verboseLog("[minimuxer] [net] testTCP(\(ip):\(port)) invalid IPv6 address") }
                return TCPProbeResult(reachable: false, errnoCode: EINVAL, errorName: "invalid IPv6", elapsedMs: 0)
            }
            #if os(macOS) || os(iOS)
            addr6.sin6_len = __uint8_t(MemoryLayout<sockaddr_in6>.size)
            #endif
            addr6.sin6_family = sa_family_t(AF_INET6)
            addr6.sin6_port = port.bigEndian
        } else {
            guard inet_pton(AF_INET, ip, &addr4.sin_addr) == 1 else {
                if !quiet { verboseLog("[minimuxer] [net] testTCP(\(ip):\(port)) invalid IPv4 address") }
                return TCPProbeResult(reachable: false, errnoCode: EINVAL, errorName: "invalid IPv4", elapsedMs: 0)
            }
            #if os(macOS) || os(iOS)
            addr4.sin_len = __uint8_t(MemoryLayout<sockaddr_in>.size)
            #endif
            addr4.sin_family = sa_family_t(AF_INET)
            addr4.sin_port = port.bigEndian
        }

        let family = isIPv6 ? AF_INET6 : AF_INET
        let fd = socket(family, SOCK_STREAM, 0)
        guard fd >= 0 else {
            let err = errno
            if !quiet { verboseLog("[minimuxer] [net] testTCP(\(ip):\(port)) socket creation failed (\(posixErrorName(err)))") }
            return TCPProbeResult(reachable: false, errnoCode: err, errorName: posixErrorName(err), elapsedMs: 0)
        }
        defer { close(fd) }

        // Non-blocking mode
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        let connectResult: Int32
        if isIPv6 {
            connectResult = withUnsafePointer(to: &addr6) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
                }
            }
        } else {
            connectResult = withUnsafePointer(to: &addr4) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }

        if connectResult == 0 {
            let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - startTime) * 1000)
            if !quiet { verboseLog("[minimuxer] [net] testTCP(\(ip):\(port)) -> connected immediately (took \(elapsedMs)ms)") }
            return TCPProbeResult(reachable: true, errnoCode: 0, errorName: "OK", elapsedMs: elapsedMs)
        }

        let connectErrno = errno
        if connectErrno != EINPROGRESS {
            let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - startTime) * 1000)
            let name = posixErrorName(connectErrno)
            if !quiet { verboseLog("[minimuxer] [net] testTCP(\(ip):\(port)) -> connect failed immediately: \(name) (took \(elapsedMs)ms)") }
            return TCPProbeResult(reachable: false, errnoCode: connectErrno, errorName: name, elapsedMs: elapsedMs)
        }

        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let result = poll(&pfd, 1, Int32(timeoutMs))
        let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - startTime) * 1000)

        if result == 0 {
            if !quiet { verboseLog("[minimuxer] [net] testTCP(\(ip):\(port)) -> failed: timed out (\(timeoutMs)ms)") }
            return TCPProbeResult(reachable: false, errnoCode: ETIMEDOUT, errorName: "ETIMEDOUT(\(timeoutMs)ms)", elapsedMs: elapsedMs)
        }

        if result < 0 {
            let err = errno
            let name = posixErrorName(err)
            if !quiet { verboseLog("[minimuxer] [net] testTCP(\(ip):\(port)) -> poll syscall error: \(name) (took \(elapsedMs)ms)") }
            return TCPProbeResult(reachable: false, errnoCode: err, errorName: name, elapsedMs: elapsedMs)
        }

        // Always inspect SO_ERROR even when POLLERR/POLLHUP is set so we know ECONNREFUSED vs EHOSTUNREACH
        var socketError: Int32 = 0
        var errorLen = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &errorLen)

        let hasOutput = (pfd.revents & Int16(POLLOUT)) != 0
        let hasError = (pfd.revents & (Int16(POLLERR) | Int16(POLLHUP) | Int16(POLLNVAL))) != 0

        if hasOutput && !hasError && socketError == 0 {
            if !quiet { verboseLog("[minimuxer] [net] testTCP(\(ip):\(port)) -> connected (took \(elapsedMs)ms)") }
            return TCPProbeResult(reachable: true, errnoCode: 0, errorName: "OK", elapsedMs: elapsedMs)
        }

        let effectiveErr = socketError != 0 ? socketError : ECONNREFUSED
        let errLabel = socketError != 0
            ? "\(posixErrorName(socketError)) [revents=0x\(String(pfd.revents, radix: 16))]"
            : "poll error (result=\(result), revents=0x\(String(pfd.revents, radix: 16)))"
        if !quiet { verboseLog("[minimuxer] [net] testTCP(\(ip):\(port)) -> failed: \(errLabel) (took \(elapsedMs)ms)") }
        return TCPProbeResult(reachable: false, errnoCode: effectiveErr, errorName: errLabel, elapsedMs: elapsedMs)
    }

    // Probes whether a TCP port is open on IPv4 or IPv6 with a timeout
    public static func testTCP(ip: String, port: UInt16, timeoutMs: Int = MinimuxerConstants.defaultTCPProbeTimeoutMs) -> Bool {
        probeTCP(ip: ip, port: port, timeoutMs: timeoutMs, quiet: false).reachable
    }
}
