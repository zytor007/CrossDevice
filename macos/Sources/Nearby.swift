import Darwin
import Foundation

/// Bonjour locates an open pairing window. Device trust is established by QUIC
/// and the two user confirmations after connecting to the selected address.
final class Nearby: NSObject, ObservableObject, NetServiceBrowserDelegate, NetServiceDelegate {
    static let serviceType = "_cd-pair._udp."
    struct Candidate: Identifiable {
        let id: String
        let name: String
        let address: String
    }
    @Published private(set) var candidates: [Candidate] = []
    @Published private(set) var unavailable = false
    @Published private(set) var publishFailed = false
    private var browser: NetServiceBrowser?
    private var resolving: [String: NetService] = [:]
    private var publication: NetService?

    func publish(name: String, port: UInt16) {
        stopPublishing()
        let service = NetService(domain: "local.", type: Self.serviceType, name: name, port: Int32(port))
        publication = service
        service.delegate = self
        service.publish()
    }
    func stopPublishing() {
        publication?.delegate = nil
        publication?.stop()
        publication = nil
        publishFailed = false
    }
    func search() {
        guard browser == nil else { return }
        unavailable = false
        let new = NetServiceBrowser()
        browser = new
        new.delegate = self
        new.searchForServices(ofType: Self.serviceType, inDomain: "local.")
    }
    func stopSearching() {
        browser?.delegate = nil
        browser?.stop()
        browser = nil
        for service in resolving.values {
            service.delegate = nil
            service.stop()
        }
        resolving.removeAll()
        candidates.removeAll()
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard resolving[service.name] == nil else { return }
        resolving[service.name] = service
        service.delegate = self
        service.resolve(withTimeout: 4)
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        if let old = resolving.removeValue(forKey: service.name) {
            old.delegate = nil
            old.stop()
        }
        candidates.removeAll { $0.id == service.name }
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch error: [String: NSNumber]) {
        unavailable = true
    }
    func netService(_ sender: NetService, didNotPublish error: [String: NSNumber]) {
        if sender === publication { publishFailed = true }
    }
    func netServiceDidResolveAddress(_ sender: NetService) {
        guard resolving[sender.name] === sender, sender.port > 0, sender.port <= 65535 else { return }
        for data in sender.addresses ?? [] {
            guard data.count >= MemoryLayout<sockaddr_in>.size else { continue }
            var address = data.withUnsafeBytes { $0.loadUnaligned(as: sockaddr_in.self) }
            guard address.sin_family == sa_family_t(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &address.sin_addr, &host, socklen_t(host.count)) != nil else { continue }
            let endpoint = "\(String(cString: host)):\(sender.port)"
            candidates.removeAll { $0.id == sender.name }
            candidates.append(Candidate(id: sender.name, name: sender.name, address: endpoint))
            candidates.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return
        }
    }
}
