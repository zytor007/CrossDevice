import Darwin
import Foundation

struct PeerEvent: Decodable {
    let event: String
    // Local monotonic time is independent of the peer's clock.
    func expired(since readAt: ContinuousClock.Instant, at now: ContinuousClock.Instant = .now) -> Bool {
        (event == "input" || (event == "state" && (phase == "pending" || phase == "remote")))
            && readAt.duration(to: now) >= .milliseconds(750)
    }
    var id: String?
    var fingerprint: String?
    var name: String?
    var text: String?
    var digest: String?
    var code: String?
    var address: String?
    var phase: String?
    var delayed: Bool?
    var reconfirmed: Bool?
    var path: String?
    var entry: [Int]?
    var usable: [Double]?
    var screens: [ScreenSample]?
    var revision: String?
    var side: String?
    var valid, estimated: Bool?
    var serial: UInt64?
    var request: UInt64?
    var applied: Bool?
    var rate: Int64?
    var eta: Int64?
    var bytes: Int64?
    var total: Int64?
    var message: String?
    var devices: [Nearby.Candidate]?
}

/// Drain stdout before publishing exit, including a final receipt in the last read.
final class PeerProcess {
    private let process = Process()
    private let input = Pipe()

    init(executable: URL, arguments: [String], event: @escaping (PeerEvent) -> Void,
         finished: @escaping (Int32) -> Void) throws {
        let output = Pipe()
        process.executableURL = executable
        process.arguments = ["--events"] + arguments
        var environment = ProcessInfo.processInfo.environment
        environment["CROSSDEVICE_WORKSPACE_PID"] = String(getpid())
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let child = process
        DispatchQueue.global(qos: .userInitiated).async {
            let reader = output.fileHandleForReading
            var buffer = Data()
            let decoder = JSONDecoder()
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let newline = buffer.firstIndex(of: 10) {
                    if let value = try? decoder.decode(PeerEvent.self, from: buffer[..<newline]) {
                        let readAt = ContinuousClock.now
                        DispatchQueue.main.async {
                            if value.expired(since: readAt) {
                                event(PeerEvent(event: "local_expiry"))
                            } else { event(value) }
                        }
                    }
                    buffer.removeSubrange(...newline)
                }
            }
            child.waitUntilExit()
            let status = child.terminationStatus
            DispatchQueue.main.async { finished(status) }
        }
    }

    func answer(_ value: String) throws {
        try input.fileHandleForWriting.write(contentsOf: Data((value + "\n").utf8))
    }

    func stop() {
        if process.isRunning { process.interrupt() }
    }
}

struct Endpoint: Equatable {
    let host: String
    let port: UInt16

    init?(_ text: String) {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colon = raw.lastIndex(of: ":"), let number = UInt16(raw[raw.index(after: colon)...]),
              number > 0 else { return nil }
        let left = String(raw[..<colon])
        var v4 = in_addr()
        var v6 = in6_addr()
        if left.hasPrefix("["), left.hasSuffix("]") {
            let parts = left.dropFirst().dropLast().split(separator: "%", omittingEmptySubsequences: false)
            guard (1...2).contains(parts.count), inet_pton(AF_INET6, String(parts[0]), &v6) == 1,
                  parts.count == 1 || UInt32(parts[1]) != nil else { return nil }
        } else {
            guard inet_pton(AF_INET, left, &v4) == 1 else { return nil }
        }
        host = left
        port = number
    }
    var string: String { "\(host):\(port)" }
    var isDestination: Bool { host != "0.0.0.0" && host != "[::]" }
}

enum LocalNetwork {
    static func addresses() -> [String] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return [] }
        defer { freeifaddrs(first) }
        var items: [(String, String)] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let item = entry.pointee
            guard let address = item.ifa_addr, address.pointee.sa_family == AF_INET,
                  item.ifa_flags & UInt32(IFF_UP) != 0,
                  item.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &name,
                           socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 {
                items.append((String(cString: item.ifa_name), String(cString: name)))
            }
        }
        let sorted = items.sorted {
            ($0.0.hasPrefix("en") ? 0 : 1, $0.0) < ($1.0.hasPrefix("en") ? 0 : 1, $1.0)
        }
        var seen = Set<String>()
        return sorted.map(\.1).filter { seen.insert($0).inserted }
    }
}

/// Geometry only. OS display names and handles stay local.
struct ScreenSample: Codable, Equatable {
    let x, y, width, height, pixels_w, pixels_h: Int
    let scale: Double
    let mm_w, mm_h: Double?
    let rotation: Int?
    var caption: String {
        let angle = rotation.map { " · \($0)°" } ?? ""
        return "\(width) × \(height) · \(pixels_w) × \(pixels_h) px · \(scale)×" + angle + " · (\(x), \(y))"
    }
}

struct ScreenRoute: Codable, Equatable {
    let revision, side: String
    let source, target, offset, dead, position: Int
    var request: UInt64?
}
