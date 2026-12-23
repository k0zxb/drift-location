import CryptoKit
import DriftWG
import Foundation
import Network

/// Drift's end of the loopback tunnel. The WireGuard app provides the other end.
enum Tunnel {
    static let port: UInt16 = 52917

    /// Whether the WireGuard app has connected to us recently.
    static var isConnected: Bool { drift_wg_connected() == 1 }

    @discardableResult
    static func start() -> Bool {
        guard let keys = try? Keys.load() else { return false }
        let server = [UInt8](keys.server.rawRepresentation)
        let client = [UInt8](keys.phone.publicKey.rawRepresentation)
        return drift_wg_start(server, client, port) == 0
    }

    /// Writes the profile that gets imported into the WireGuard app.
    static func exportProfile() throws -> URL {
        let keys = try Keys.load()
        let profile = """
        [Interface]
        PrivateKey = \(keys.phone.rawRepresentation.base64EncodedString())
        Address = 10.7.0.10/32
        MTU = 1280

        [Peer]
        PublicKey = \(keys.server.publicKey.rawRepresentation.base64EncodedString())
        AllowedIPs = 10.7.0.1/32
        Endpoint = 127.0.0.1:\(port)
        PersistentKeepalive = 15

        """
        let url = URL.temporaryDirectory.appending(path: "Drift.conf")
        try profile.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// Made on first use and kept on this phone, so no two installs share keys.
    private struct Keys {
        let server: Curve25519.KeyAgreement.PrivateKey
        let phone: Curve25519.KeyAgreement.PrivateKey

        static func load() throws -> Keys {
            let url = try Storage.folder("Tunnel").appending(path: "keys")
            if let data = try? Data(contentsOf: url), data.count == 64 {
                return Keys(server: try .init(rawRepresentation: data.prefix(32)),
                            phone: try .init(rawRepresentation: data.suffix(32)))
            }
            let keys = Keys(server: .init(), phone: .init())
            try (keys.server.rawRepresentation + keys.phone.rawRepresentation)
                .write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return keys
        }
    }
}

/// iOS usually offers remote pairing on port 49152, but not always. This asks Bonjour for the ports in use.
enum PortDiscovery {
    private final class Found: @unchecked Sendable {
        private let lock = NSLock()
        private var ports: [UInt16] = []
        private var connections: [NWConnection] = []

        func add(_ port: UInt16) { lock.withLock { if !ports.contains(port) { ports.append(port) } } }
        func keep(_ connection: NWConnection) { lock.withLock { connections.append(connection) } }
        func finish() -> [UInt16] {
            lock.withLock {
                connections.forEach { $0.cancel() }
                connections = []
                return ports
            }
        }
    }

    /// Blocks for `seconds`. Call it off the main thread.
    static func ports(for service: String, seconds: Double) -> [UInt16] {
        let found = Found()
        let queue = DispatchQueue(label: "drift.discovery")
        let browser = NWBrowser(for: .bonjour(type: service, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { _, changes in
            for case .added(let result) in changes {
                let connection = NWConnection(to: result.endpoint, using: .tcp)
                found.keep(connection)
                connection.stateUpdateHandler = { [weak connection] state in
                    if case .ready = state,
                       case .hostPort(_, let port)? = connection?.currentPath?.remoteEndpoint {
                        found.add(port.rawValue)
                    }
                }
                connection.start(queue: queue)
            }
        }
        browser.start(queue: queue)
        Thread.sleep(forTimeInterval: seconds)
        browser.cancel()
        return found.finish()
    }
}
