//
//  DeviceConnectionManager.swift
//  Minimuxer
//
//  Created by Magesh K on 16/08/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

import Foundation
internal import MinimuxerCommon
internal import DeviceGatewayAPI

actor DeviceConnectionManager {
    let deviceProvider: DeviceProvider
    var gateway: any DeviceGatewayAPI {
        deviceProvider.gateway
    }

    private var interfacesCache: Set<NetInfo> = []
    private var connectionConfigCache: ConnectionConfigBinding?
    private var lastConnectionMode: DeviceConnectionMode? = nil
    private var lastPairingProtocol: PairingProtocol? = nil
    private var lastServicePort: UInt16? = nil
    
    // local vpn params
    var vpnIface: TunnelNetInfo?
    var reportedPeerIp: String?
    var derivedPeerIp: String?
    var derivedPeerSubnetMask: String?
    var isDerivedPeerIpReachable = false
    var overridePeerIp: String?
    var isOverridePeerIpReachable = false
    var fallbackEndpointIp: String?
    var isFallbackEndpointReachable = false

    // remote server params
    var remoteServerIp: String?
    var isRemoteServerIpReachable = false

    private let lock = NSLock()
    private nonisolated(unsafe) var cachedDeviceProbeTimeout: Int

    nonisolated var deviceProbeTimeout: Int {
        get { lock.withLock { cachedDeviceProbeTimeout } }
        set { lock.withLock { cachedDeviceProbeTimeout = newValue } }
    }

    init(deviceProvider: DeviceProvider, deviceProbeTimeout: Int = MinimuxerConstants.defaultTCPProbeTimeoutMs) {
        self.deviceProvider = deviceProvider
        self.cachedDeviceProbeTimeout = deviceProbeTimeout
    }

    func bindConnectionConfig(_ binding: ConnectionConfigBinding) {
        connectionConfigCache = binding
        // ensure started if not started already
        let connectionMode = binding.getConnectionMode()
        verboseLog("""
        [minimuxer] [iface] preferred connection mode set in binding
          • mode: .\(connectionMode) 
          • overrideTunnelPeerIp: \(binding.getOverrideTunnelPeerIp()) 
          • remoteServerIp: \(binding.getRemoteServerIp()) 
        
        """)
    }
    
    func getPreferredConnectionMode() -> DeviceConnectionMode {
        connectionConfigCache?.getConnectionMode() ?? .notConfigured
    }

    private func tcpProbe(_ ip: String?) async -> Bool {
        guard let ip, !ip.isEmpty else {
            debugLog("[minimuxer] [iface] tcpProbe skipped — IP is nil or empty")
            return false
        }
        let currentProtocol = gateway.pairingFileType
        let currentPort = gateway.servicePort
        var reachable = NetworkUtils.testTCP(ip: ip, port: currentPort, timeoutMs: deviceProbeTimeout)

        // Never invoke port re-resolution / setPort while a live tunnel is already active,
        // because setPort() invalidates the live adapter & handshake!
        if !reachable, !gateway.hasActiveTunnel, let resolver = connectionConfigCache?.resolveServicePort {
            let current = ServicePort(protocolType: currentProtocol, port: currentPort)
            let resolved = await resolver(current)

            if resolved.port != currentPort {
                // retry probe after resolving new target port
                let newPortReachable = NetworkUtils.testTCP(ip: ip, port: resolved.port, timeoutMs: deviceProbeTimeout)
                if newPortReachable {
                    gateway.setPort(resolved.port, for: currentProtocol)
                    reachable = true
                }
            }
        }
        debugLog("[minimuxer] [iface] tcpProbe \(ip):\(gateway.servicePort) (protocol: .\(gateway.pairingFileType)) -> \(reachable ? "reachable" : "unreachable")")
        return reachable
    }

    @discardableResult
    func refresh(quietScan: Bool = false) async -> Bool {
        let connectionMode = getPreferredConnectionMode()
        let currentProtocol = gateway.pairingFileType
        let currentPort = gateway.servicePort
        defer {
            lastConnectionMode = connectionMode
            lastPairingProtocol = gateway.pairingFileType
            lastServicePort = gateway.servicePort
        }

        switch connectionMode {
            case .notConfigured:
                debugLog("[minimuxer] [iface] connection mode not configured. skipping refresh...")
                return false
            
            case .localVPN:
                // cache last state in locals
                let lastInterfacesCache = interfacesCache
                let lastVpnIface = vpnIface
                let lastReportedPeer = reportedPeerIp
                let lastDerivedPeer = derivedPeerIp
                let lastDerivedPeerMask = derivedPeerSubnetMask
                let lastOverrideIp = overridePeerIp
                let lastIsDerivedPeerIpReachable = isDerivedPeerIpReachable
                let lastIsOverridePeerIpReachable = isOverridePeerIpReachable
                let lastFallbackEndpointIp = fallbackEndpointIp
                let lastIsFallbackEndpointReachable = isFallbackEndpointReachable
                // set new states
                interfacesCache = NetworkIfaceScanner.scan(quiet: quietScan)

                // CRITICAL for 4G/5G cellular (Airplane Mode -> Cellular transition):
                // Once an encrypted RSD tunnel (adapter + handshake) is LIVE over utun, iOS stops
                // accepting *new* TCP connections on utun4:60063 when Cellular returns, while the
                // ALREADY-ESTABLISHED TCP tunnel inside utun4 stays open. Never tear it down just
                // because a new TCP probe gets ECONNREFUSED while utun is still up!
                let candidateTunnels = Self.resolveCandidateTunnels(from: interfacesCache)
                if gateway.hasActiveTunnel && !candidateTunnels.isEmpty {
                    debugLog("[minimuxer] [iface] live RSD tunnel active on \(candidateTunnels.map(\.name).joined(separator: ",")) — preserving current tunnel endpoint across network change")
                    return false
                }
                if gateway.hasActiveTunnel && candidateTunnels.isEmpty {
                    debugLog("[minimuxer] [iface] VPN utun interface disappeared while tunnel was active — forcing clean endpoint teardown")
                    vpnIface = nil
                    reportedPeerIp = nil
                    derivedPeerIp = nil
                    derivedPeerSubnetMask = nil
                    isDerivedPeerIpReachable = false
                    isOverridePeerIpReachable = false
                    fallbackEndpointIp = nil
                    isFallbackEndpointReachable = false
                    connectionConfigCache?.setTunnelIfaceIp(nil)
                    connectionConfigCache?.setTunnelIfaceSubnetMask(nil)
                    connectionConfigCache?.setTunnelPeerIp(nil)
                    connectionConfigCache?.setTunnelPeerSubnetMask(nil)
                    connectionConfigCache?.setTunnelPeerReachable(false)
                    connectionConfigCache?.setOverrideTunnelPeerReachable(false)
                    return true
                }
                
                let (resolvedTunnel, candidatePeer, isDerivedReachable) = await resolveLocalVPNTunnel(from: interfacesCache)
                vpnIface = resolvedTunnel
                reportedPeerIp = resolvedTunnel?.linkLayerDestinationIP?.v4?.host
                derivedPeerIp = candidatePeer?.ip
                derivedPeerSubnetMask = candidatePeer?.mask
                isDerivedPeerIpReachable = isDerivedReachable

                let rawOverrideIp = connectionConfigCache?.getOverrideTunnelPeerIp()
                overridePeerIp = (rawOverrideIp?.isEmpty ?? true) ? nil : rawOverrideIp
                isOverridePeerIpReachable = await tcpProbe(overridePeerIp)

                // Tier 2 fallback: only probe Bonjour-resolved IPs, utun self-IP (for reversed
                // LocalDevVPN Device/Tunnel IP settings), and direct loopback if Tier 1 VPN peers failed.
                if isDerivedPeerIpReachable || isOverridePeerIpReachable {
                    fallbackEndpointIp = nil
                    isFallbackEndpointReachable = false
                } else {
                    let fb = await resolveFallbackEndpoint(from: interfacesCache)
                    fallbackEndpointIp = fb
                    isFallbackEndpointReachable = (fb != nil)
                }
            
                let isOverrideIpUnchanged = lastOverrideIp == overridePeerIp
                let isDerivedIpUnchanged = lastDerivedPeer == derivedPeerIp && lastDerivedPeerMask == derivedPeerSubnetMask
                let isReportedIpUnchanged = lastReportedPeer == reportedPeerIp
                let isFallbackUnchanged = lastFallbackEndpointIp == fallbackEndpointIp && lastIsFallbackEndpointReachable == isFallbackEndpointReachable
                let isProtocolUnchanged = lastPairingProtocol == currentProtocol && lastServicePort == currentPort
                if lastConnectionMode == connectionMode &&
                    isProtocolUnchanged &&
                    lastInterfacesCache == interfacesCache &&
                    isOverrideIpUnchanged && isDerivedIpUnchanged && isReportedIpUnchanged &&
                    isFallbackUnchanged &&
                    lastIsDerivedPeerIpReachable == isDerivedPeerIpReachable &&
                    lastIsOverridePeerIpReachable == isOverridePeerIpReachable
                {
                    debugLog("[minimuxer] [iface] no interface state changes detected, skipping refresh")
                    return false
                }
                
                // continue updating
                debugLog("[minimuxer] [iface] using the first uTun vpn interface info")
                // set states for this mode
                // NOTE: we do not alter user configured remote override peer IP
                connectionConfigCache?.setTunnelIfaceIp(vpnIface?.interfaceAddresses.v4.first?.host)
                connectionConfigCache?.setTunnelIfaceSubnetMask(vpnIface?.interfaceAddresses.v4.first?.mask)
                connectionConfigCache?.setTunnelPeerIp(derivedPeerIp ?? fallbackEndpointIp)
                connectionConfigCache?.setTunnelPeerSubnetMask(derivedPeerSubnetMask)
                connectionConfigCache?.setTunnelPeerReachable(isDerivedPeerIpReachable || isFallbackEndpointReachable)
                connectionConfigCache?.setOverrideTunnelPeerReachable(isOverridePeerIpReachable)
                // clear auto discovered reachability state
                connectionConfigCache?.setRemoteReachable(false)
            
                debugLog("""
                [minimuxer] [iface] refresh - rescan routes
                  • mode: .\(connectionMode)
                  • local iface count: \(interfacesCache.count)
                  • probable-vpn host: \(vpnIface?.interfaceAddresses.v4.first?.host ?? "nil")
                  • probable-vpn mask: \(vpnIface?.interfaceAddresses.v4.first?.mask ?? "nil")
                  • probable-vpn destination gateway IP: \(reportedPeerIp ?? "nil")
                  • probable-vpn derived peer IP: \(derivedPeerIp ?? "nil")
                  • probable-vpn derived peer mask: \(derivedPeerSubnetMask ?? "nil")
                  • override peer IP: \(overridePeerIp ?? "nil")
                  • override peer reachable: \(isOverridePeerIpReachable)
                  • fallback endpoint IP: \(fallbackEndpointIp ?? "nil") (reachable: \(isFallbackEndpointReachable))
                
                """)
                return true

            case .remoteServer:
                let rawServerIp = connectionConfigCache?.getRemoteServerIp()
                let serverIp = (rawServerIp?.isEmpty ?? true) ? nil : rawServerIp
                let reachable = await tcpProbe(serverIp)
                let isProtocolUnchanged = lastPairingProtocol == currentProtocol && lastServicePort == currentPort
                if self.lastConnectionMode == connectionMode && isProtocolUnchanged && serverIp == remoteServerIp && reachable == isRemoteServerIpReachable {
                    debugLog("[minimuxer] [iface] no remote server state changes detected, skipping refresh")
                    return false
                }
                remoteServerIp = serverIp
                isRemoteServerIpReachable = reachable
                // set states for this mode
                // NOTE: we do not alter user configured remote server IP
                connectionConfigCache?.setRemoteReachable(reachable)
                // clear auto discovered states but not explicit override!
                connectionConfigCache?.setTunnelIfaceIp(nil)
                connectionConfigCache?.setTunnelIfaceSubnetMask(nil)
                connectionConfigCache?.setTunnelPeerIp(nil)
                connectionConfigCache?.setTunnelPeerSubnetMask(nil)
                connectionConfigCache?.setTunnelPeerReachable(false)
                connectionConfigCache?.setOverrideTunnelPeerReachable(false)
                reportedPeerIp = nil
            
                debugLog("""
                [minimuxer] [iface] refresh
                  • mode: .\(connectionMode)
                  • remote server IP: \(remoteServerIp ?? "nil")
                  • remote server reachable: \(isRemoteServerIpReachable)
                
                """)
                return true
        }
    }

    struct CandidatePeer: Equatable, Sendable {
        let tunnel: TunnelNetInfo
        let ip: String
        let mask: String?
    }

    static func resolveCandidateTunnels(from interfaces: Set<NetInfo>) -> [TunnelNetInfo] {
        let ipv4Tunnels = interfaces
            .compactMap { $0 as? TunnelNetInfo }
            .filter { $0.tunnelType == .utun && !$0.interfaceAddresses.v4.isEmpty }
        // Prioritize IPv4-only utun interfaces (SideStore standard), then dual-stack IPv4+IPv6 utun
        // (frequently seen on 4G/5G cellular carriers with IPv6/NAT64).
        let ipv4Only = ipv4Tunnels.filter { $0.interfaceAddresses.v6.isEmpty }.sorted { $0.name < $1.name }
        let dualStack = ipv4Tunnels.filter { !$0.interfaceAddresses.v6.isEmpty }.sorted { $0.name < $1.name }
        return ipv4Only + dualStack
    }

    static func resolveCandidatePeers(from interfaces: Set<NetInfo>) -> [CandidatePeer] {
        resolveCandidateTunnels(from: interfaces).flatMap { resolveCandidatePeers(for: $0) }
    }

    private func resolveLocalVPNTunnel(from interfaces: Set<NetInfo>) async -> (tunnel: TunnelNetInfo?, candidatePeer: CandidatePeer?, isReachable: Bool) {
        // pick all candidate peer ips
        let candidates = Self.resolveCandidatePeers(from: interfaces)
        guard !candidates.isEmpty else { return (nil, nil, false) }

        // parallelized tcp service port probing on all candidate ips
        let resolved = await withTaskGroup(of: CandidatePeer?.self, returning: CandidatePeer?.self) { group in
            for candidate in candidates {
                group.addTask { await self.tcpProbe(candidate.ip) ? candidate : nil }
            }
            for await case let candidate? in group {
                group.cancelAll()
                return candidate
            }
            return nil
        }

        if let resolved {
            return (resolved.tunnel, resolved, true)
        }

        return (nil, nil, false)
    }

    private static func isUnusableFallbackEndpoint(_ ip: String) -> Bool {
        let lower = ip.lowercased()
        return lower == "::1"
            || lower.hasPrefix("127.")
            || lower.hasPrefix("169.254.")
            || lower.hasPrefix("fe80:")
            || lower.hasSuffix("%lo0")
    }

    private func resolveFallbackEndpoint(from interfaces: Set<NetInfo>) async -> String? {
        // Collect all local self-IPs so we NEVER connect to our own interface IP
        // (connecting to our own utun IP like 10.7.0.10 bypasses the VPN over kernel lo0,
        // causing remotepairingd to silently drop attemptPairVerify!).
        var localSelfIps = Set<String>()
        for iface in interfaces {
            for addr in iface.interfaceAddresses.v4 {
                localSelfIps.insert(addr.host)
            }
            for addr6 in iface.interfaceAddresses.v6 {
                localSelfIps.insert(addr6.lowercased())
            }
        }

        var candidates: [String] = []
        var seen = Set<String>()
        func add(_ ip: String?) {
            guard let ip = ip?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !ip.isEmpty,
                  !Self.isUnusableFallbackEndpoint(ip),
                  !localSelfIps.contains(ip),
                  !localSelfIps.contains(ip.lowercased()),
                  !seen.contains(ip) else { return }
            seen.insert(ip)
            candidates.append(ip)
        }

        // Only consider non-loopback, non-link-local, non-self Bonjour-resolved LAN/Wi-Fi addresses
        for ip in connectionConfigCache?.getExtraCandidateIps?() ?? [] {
            add(ip)
        }

        for candidate in candidates {
            if await tcpProbe(candidate) {
                debugLog("[minimuxer] [iface] Tier-2 fallback endpoint reachable: \(candidate):\(gateway.servicePort)")
                return candidate
            }
        }
        return nil
    }

    private static func isValidCandidatePeer(_ ip: String, for tunnel: TunnelNetInfo) -> Bool {
        guard !ip.isEmpty,
               ip != "0.0.0.0",             // reject catch all  addr (not unicast connectable)
               ip != "default",             // reject default    addr (not unicast connectable)
               ip != "255.255.255.255",     // reject broadcast  addr (not unicast connectable)
              !ip.hasPrefix("127."),        // reject localhost  addr (not preferred coz ourself)
              !ip.hasPrefix("224."),        // reject multicast  addr (not unicast connectable)
              !ip.hasPrefix("239.") else    // private multicast addr (not unicast connectable)
        {
            return false
        }
        // Reject self-addresses
        let isSelf = tunnel.interfaceAddresses.v4.contains { $0.host == ip }
        return !isSelf
    }

    private static func resolveCandidatePeers(for tunnel: TunnelNetInfo) -> [CandidatePeer] {
        var candidates: [CandidatePeer] = []
        var seen = Set<String>()

        func addCandidate(_ ip: String?, mask: String?) {
            guard let ip = ip, isValidCandidatePeer(ip, for: tunnel), !seen.contains(ip) else { return }
            seen.insert(ip)
            let candidate = CandidatePeer(tunnel: tunnel, ip: ip, mask: mask)
            candidates.append(candidate)
        }

        // Priority 1: Destination Gateway from route table
        for route in tunnel.destinationRoutes {
            addCandidate(route.gatewayIPv4, mask: "255.255.255.255")
        }
        // Priority 2a: Specific host (/32) routes from route table (e.g. WireGuard AllowedIPs = 10.7.0.1/32,
        // or LocalDevVPN/LocSPTunnel explicit peer route) before broader subnet routes like 10.7.0.0/24.
        for route in tunnel.destinationRoutes where route.destinationIPv4Mask == "255.255.255.255" {
            addCandidate(route.destinationIPv4, mask: route.destinationIPv4Mask)
        }
        // Priority 2b: Non-/32 destination routes (skipping .0 network base addresses on /24 subnets)
        for route in tunnel.destinationRoutes where route.destinationIPv4Mask != "255.255.255.255" {
            if let dst = route.destinationIPv4, dst.hasSuffix(".0") && route.destinationIPv4Mask == "255.255.255.0" {
                continue
            }
            addCandidate(route.destinationIPv4, mask: route.destinationIPv4Mask)
        }
        // Priority 3: Point-to-point link layer destination
        addCandidate(tunnel.linkLayerDestinationIP?.v4?.host, mask: "255.255.255.255")

        // Priority 4: LocalDevVPN / StosVPN cellular fallback peer derivation
        // On cellular networks iOS may only install a subnet route without a dedicated host peer route.
        for addr in tunnel.interfaceAddresses.v4 {
            let octets = addr.host.split(separator: ".")
            if octets.count == 4, let last = Int(octets[3]) {
                let prefix = "\(octets[0]).\(octets[1]).\(octets[2])"
                if last == 0 || last == 2 {
                    addCandidate("\(prefix).1", mask: addr.mask)
                } else if last == 1 {
                    addCandidate("\(prefix).2", mask: addr.mask)
                }
            }
            if addr.host.hasPrefix("10.7.") {
                addCandidate("10.7.0.1", mask: "255.255.255.255")
            }
        }

        return candidates
    }
}
