import Foundation
import Minimuxer

struct DiscoveredBonjourService: Identifiable, Hashable, Sendable {
    let name: String
    let type: String
    let hostName: String
    let port: UInt16

    var id: String { "\(type):\(name):\(port)" }
}

/// Discovers dynamic iOS RemotePairing (`_remotepairing._tcp.`) ports over Bonjour,
/// matching SideStore's `resolveServicePort` / Network Discovery behavior when iOS
/// shifts `remotepairingd` off default port 49152.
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

        let results = Array(Set(discovered)).sorted {
            if $0.port != $1.port { return $0.port < $1.port }
            return $0.name < $1.name
        }
        let cont = continuation
        continuation = nil
        cont?.resume(returning: results)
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
        let entry = DiscoveredBonjourService(
            name: sender.name,
            type: sender.type,
            hostName: sender.hostName ?? "",
            port: UInt16(sender.port)
        )
        discovered.append(entry)
        LocSPLogger.shared.log(.info, category: "Bonjour", "Risolto \(entry.type) '\(entry.name)' host=\(entry.hostName) port=\(entry.port)")
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        LocSPLogger.shared.log(.debug, category: "Bonjour", "didNotResolve '\(sender.name)': \(errorDict)")
    }
}
