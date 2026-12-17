import Foundation

/// DNS-SD sightings only live in memory. A match suggests a route, never a new trust record.
final class Nearby: ObservableObject {
    struct Candidate: Identifiable, Decodable {
        let id, name, platform, service, fingerprint, address: String
        let addresses: [String]
    }
    @Published private(set) var devices: [Candidate] = []
    @Published private(set) var unavailable = false
    @Published private(set) var enabled = false
    var candidates: [Candidate] { devices.filter { $0.service == "pair" } }
    func inbox(_ peer: String) -> Candidate? {
        guard !peer.isEmpty else { return nil }
        return devices.first { $0.service == "files" && $0.fingerprint == peer }
    }
    static func inboxAddresses(for peer: String, in candidates: [Candidate]) -> [String] {
        guard !peer.isEmpty else { return [] }
        var seen = Set<String>()
        return candidates.filter { $0.service == "files" && $0.fingerprint == peer }
            .flatMap(\.addresses).filter { seen.insert($0).inserted }
    }
    static func suggestedInbox(for peer: String, previous: String?, in candidates: [Candidate]) -> String? {
        guard !peer.isEmpty else { return nil }
        let choices = inboxAddresses(for: peer, in: candidates)
        if let previous, choices.contains(previous) { return previous }
        return choices.first ?? previous
    }

    private var process: PeerProcess?
    private var generation = UUID()
    private var publications: [String: String] = [:]

    func start(executable: URL, profile: URL, name: String) {
        guard process == nil else { return }
        enabled = true
        unavailable = false
        let id = UUID()
        generation = id
        do {
            process = try PeerProcess(executable: executable, arguments: [profile.path, name, "discover"]) { [weak self] event in
                guard let self, self.generation == id else { return }
                if event.event == "nearby" { self.devices = event.devices ?? [] }
            } finished: { [weak self] _ in
                guard let self, self.generation == id else { return }
                self.process = nil
                self.devices = []
                self.unavailable = true
            }
            for (kind, address) in publications { try process?.answer("\(kind) \(address)") }
        } catch { unavailable = true }
    }

    func refresh() { try? process?.answer("refresh") }
    func set(_ kind: String, _ address: String?) {
        publications[kind] = address
        try? process?.answer("\(kind) \(address ?? "off")")
    }
    func stop() {
        generation = UUID()
        enabled = false
        unavailable = false
        process?.stop()
        process = nil
        devices = []
    }
}
