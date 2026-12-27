import Foundation
import Darwin
import Minimuxer

struct DiscoveredBonjourService: Identifiable, Hashable, Sendable {
    let name: String
    let type: String
    let hostName: String
    let port: UInt16
    let addresses: [String]

    var id: String { "\(type):\(name):\(port)" }
}

/// Discovers dynamic iOS RemotePairing (`_remotepairing._tcp.`) ports AND resolved IPv4/IPv6
/// addresses over Bonjour, matching SideStore's Network Discovery behavior when iOS shifts
/// `remotepairingd` off default port 49152 or exposes it over specific local interfaces.
final class BonjourPortDiscovery: NSObject, NetServiceBrowserDelegate, NetServiceDelegate, @unchecked Sendable {
    private let serviceType: String
    private let domain: String
    private var browser: NetServiceBrowser?
    private var resolvingServices: [NetService] = []
    private var discovered: [DiscoveredBonjourService] = []
    private var continuation: CheckedContinuation<[DiscoveredBonjourService], Never>?
    private var timeoutWorkItem: DispatchWorkItem?
    private var finished = false

    private init(serviceType: String, domain: String) {
        self.serviceType = serviceType
        self.domain = domain
    }

    static func discover(
        serviceType: String = "_remotepairing._tcp.",
        domain: String = "local.",
        timeoutSeconds: TimeInterval = 2.0
    ) async -> [DiscoveredBonjourService] {
        let helper = BonjourPortDiscovery(serviceType: serviceType, domain: domain)
        return await helper.run(timeoutSeconds: timeoutSeconds)
    }

    private func run(timeoutSeconds: TimeInterval) async -> [DiscoveredBonjourService] {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                self.continuation = continuation
                let browser = NetServiceBrowser()
                browser.includesPeerToPeer = true
                browser.delegate = self
                self.browser = browser
                browser.searchForServices(ofType: self.serviceType, inDomain: self.domain)

                let work = DispatchWorkItem { [weak self] in
                    self?.finish()
                }
                self.timeoutWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + timeoutSeconds, execute: work)
            }
        }
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        browser?.stop()
        browser?.delegate = nil
        browser = nil
        for svc in resolvingServices {
            svc.stop()
            svc.delegate = nil
        }
        resolvingServices.removeAll()

        // Merge services with the same (type, name, port) keeping all unique resolved addresses
        var merged: [String: DiscoveredBonjourService] = [:]
        for item in discovered {
            if let existing = merged[item.id] {
                var allAddrs = existing.addresses
                for addr in item.addresses where !allAddrs.contains(addr) {
                    allAddrs.append(addr)
                }
                merged[item.id] = DiscoveredBonjourService(
                    name: existing.name,
                    type: existing.type,
                    hostName: existing.hostName.isEmpty ? item.hostName : existing.hostName,
                    port: existing.port,
                    addresses: allAddrs
                )
            } else {
                merged[item.id] = item
            }
        }

        let results = Array(merged.values).sorted {
            if $0.port != $1.port { return $0.port < $1.port }
            return $0.name < $1.name
        }
        let cont = continuation
        continuation = nil
        cont?.resume(returning: results)
    }

    private static func extractAddresses(from service: NetService) -> [String] {
        guard let rawAddresses = service.addresses else { return [] }
        var ipv4List: [String] = []
        var ipv6Global: [String] = []
        var ipv6LinkLocal: [String] = []

        for data in rawAddresses {
            guard data.count >= MemoryLayout<sockaddr>.size else { continue }
            data.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return }
                let family = base.assumingMemoryBound(to: sockaddr.self).pointee.sa_family
                if family == UInt8(AF_INET), data.count >= MemoryLayout<sockaddr_in>.size {
                    var sin = base.assumingMemoryBound(to: sockaddr_in.self).pointee
                    var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    if inet_ntop(AF_INET, &sin.sin_addr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil {
                        let ip = String(cString: buf)
                        if !ipv4List.contains(ip) { ipv4List.append(ip) }
                    }
                } else if family == UInt8(AF_INET6), data.count >= MemoryLayout<sockaddr_in6>.size {
                    var sin6 = base.assumingMemoryBound(to: sockaddr_in6.self).pointee
                    var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                    if inet_ntop(AF_INET6, &sin6.sin6_addr, &buf, socklen_t(INET6_ADDRSTRLEN)) != nil {
                        var ip = String(cString: buf)
                        let isLinkLocal = ip.lowercased().hasPrefix("fe80:")
                        if isLinkLocal && sin6.sin6_scope_id != 0 {
                            var ifBuf = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                            if if_indextoname(sin6.sin6_scope_id, &ifBuf) != nil {
                                ip += "%\(String(cString: ifBuf))"
                            } else {
                                ip += "%\(sin6.sin6_scope_id)"
                            }
                        }
                        if isLinkLocal {
                            if !ipv6LinkLocal.contains(ip) { ipv6LinkLocal.append(ip) }
                        } else {
                            if !ipv6Global.contains(ip) { ipv6Global.append(ip) }
                        }
                    }
                }
            }
        }

        return ipv4List + ipv6Global + ipv6LinkLocal
    }

    // MARK: - NetServiceBrowserDelegate

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        service.delegate = self
        resolvingServices.append(service)
        service.resolve(withTimeout: 1.5)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        LocSPLogger.shared.log(.warn, category: "Bonjour", "didNotSearch(\(serviceType)): \(errorDict)")
        finish()
    }

    // MARK: - NetServiceDelegate

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard sender.port > 0, sender.port <= Int(UInt16.max) else { return }
        let addrs = Self.extractAddresses(from: sender)
        let entry = DiscoveredBonjourService(
            name: sender.name,
            type: sender.type,
            hostName: sender.hostName ?? "",
            port: UInt16(sender.port),
            addresses: addrs
        )
        discovered.append(entry)
        LocSPLogger.shared.log(
            .info,
            category: "Bonjour",
            "Risolto \(entry.type) '\(entry.name)' host=\(entry.hostName) port=\(entry.port) addrs=[\(addrs.joined(separator: ", "))]"
        )
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        LocSPLogger.shared.log(.debug, category: "Bonjour", "didNotResolve '\(sender.name)': \(errorDict)")
    }
}
