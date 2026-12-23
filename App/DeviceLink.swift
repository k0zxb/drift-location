import CoreLocation
import Foundation
import IDevice

enum LinkError: LocalizedError {
    case noPairing
    case badPairing(String)
    case badAddress
    case unreachable(String)
    case tunnel(String)
    case serviceMissing(String)
    case simulation(String)
    case image(String)

    var errorDescription: String? {
        switch self {
        case .noPairing:
            return "Import your pairing file in Setup first."
        case .badPairing(let detail):
            return "That isn't a usable RPPairing file. \(detail)"
        case .badAddress:
            return "The tunnel address in Setup isn't a valid IPv4 address."
        case .unreachable(let host):
            return "The tunnel to \(host) isn't answering. Turn on the Drift tunnel in the WireGuard app and make sure Wi-Fi is on, then try again."
        case .tunnel(let detail):
            return "The phone refused the tunnel. The pairing file may be out of date. \(detail)"
        case .serviceMissing(let detail):
            return "The developer service isn't available. Check that Developer Mode is on. \(detail)"
        case .simulation(let detail):
            return "The location service returned an error. \(detail)"
        case .image(let detail):
            return "Couldn't load Apple's developer image. \(detail)"
        }
    }
}

/// Talks to this iPhone's own developer services through the loopback VPN.
/// Every C handle is only touched on `queue`, because the calls block and the handles aren't thread-safe.
final class DeviceLink: @unchecked Sendable {
    private let queue = DispatchQueue(label: "drift.link", qos: .userInitiated)

    private var adapter: OpaquePointer?
    private var handshake: OpaquePointer?
    private var server: OpaquePointer?
    private var simulation: OpaquePointer?
    private var lastEntrance: Entrance?

    // MARK: Public API

    func set(_ coordinate: CLLocationCoordinate2D,
             host: String,
             onStage: @escaping @Sendable (String) -> Void) async throws {
        try await withImage(host: host, onStage: onStage) { try self.openAndSet(coordinate, host: host) }
    }

    /// Connects as far as the location service, then closes again. The location isn't touched.
    func test(host: String, onStage: @escaping @Sendable (String) -> Void) async throws {
        try await withImage(host: host, onStage: onStage) {
            defer { self.close() }
            try self.openSession(host: host)
        }
    }

    /// Runs `work` on the queue, mounting the developer image first if its service is missing.
    private func withImage(host: String, onStage: @escaping @Sendable (String) -> Void,
                           work: @escaping () throws -> Void) async throws {
        do {
            try await run(work)
            return
        } catch LinkError.serviceMissing {
            // From iOS 17 the service only exists while the developer image is mounted,
            // and a reboot unmounts it. Mount it, then use a fresh tunnel to see the new service.
        }

        onStage("Downloading developer image…")
        let image = try await DeveloperImage.prepare()

        try Task.checkCancellation()
        onStage("Mounting developer image…")
        var mountError: Error?
        do {
            try await run { try self.mount(image, host: host) }
        } catch {
            mountError = error // It may already be mounted, so the retry below decides.
        }

        try Task.checkCancellation() // Stop may have been pressed; don't set the location again after it.
        onStage("Connecting…")
        do {
            try await run(work)
        } catch LinkError.serviceMissing(let detail) {
            throw mountError ?? LinkError.serviceMissing(detail)
        }
    }

    /// Restores the real location and closes the tunnel.
    func clear() async throws {
        try await run {
            defer { self.close() }
            guard let simulation = self.simulation else { return }
            try self.check(location_simulation_clear(simulation)) { .simulation($0) }
        }
    }

    static func validatePairing(_ data: Data) throws {
        var handle: OpaquePointer?
        let error = data.withUnsafeBytes { raw in
            rp_pairing_file_from_bytes(raw.bindMemory(to: UInt8.self).baseAddress, numericCast(raw.count), &handle)
        }
        defer { if let handle { rp_pairing_file_free(handle) } }
        if let error { throw LinkError.badPairing(consume(error)) }
        if handle == nil { throw LinkError.badPairing("") }
    }

    // MARK: Session (queue only)

    private func openSession(host: String) throws {
        do {
            try openTunnel(host: host)
            try check(remote_server_connect_rsd(adapter, handshake, &server)) { .serviceMissing($0) }
            try check(location_simulation_new(server, &simulation)) { .simulation($0) }
        } catch {
            close()
            throw error
        }
    }

    private func openAndSet(_ coordinate: CLLocationCoordinate2D, host: String) throws {
        if simulation == nil { try openSession(host: host) }
        do {
            try check(location_simulation_set(simulation, coordinate.latitude, coordinate.longitude)) { .simulation($0) }
        } catch {
            close() // The next call reconnects from scratch.
            throw error
        }
    }

    private enum Entrance: Hashable {
        case pairing(UInt16) // direct remote pairing
        case services(UInt16) // Apple's service directory, which leads to pairing

        var port: UInt16 {
            switch self {
            case .pairing(let port), .services(let port): return port
            }
        }
    }

    private func openTunnel(host: String) throws {
        close()
        var parsed = in_addr()
        guard inet_pton(AF_INET, host, &parsed) == 1 else { throw LinkError.badAddress }
        guard let path = PairingFile.existingPath else { throw LinkError.noPairing }
        var pairing: OpaquePointer?
        try check(rp_pairing_file_read(path, &pairing)) { .badPairing($0) }
        defer { if let pairing { rp_pairing_file_free(pairing) } }

        // The VPN can need a few seconds to connect. Any answer, even "refused", proves it is up.
        Tunnel.start()
        let first = lastEntrance ?? .pairing(49152)
        let deadline = Date().addingTimeInterval(12)
        while Self.probe(parsed, port: first.port, milliseconds: 2000) == .silent {
            if Date() > deadline { throw LinkError.unreachable(host) }
        }

        var failure: Error = LinkError.tunnel("No pairing service answered.")
        func attempt(_ entrances: [Entrance]) -> Bool {
            for entrance in entrances where Self.probe(parsed, port: entrance.port, milliseconds: 2000) == .open {
                do {
                    try connect(entrance, to: parsed, pairing: pairing)
                    lastEntrance = entrance
                    return true
                } catch {
                    failure = error
                    close()
                }
            }
            return false
        }

        if attempt([first]) { return }
        let usual = [Entrance.pairing(49152), .services(58783)].filter { $0 != first }
        if attempt(usual) { return }
        let advertised = PortDiscovery.ports(for: "_remotepairing._tcp", seconds: 2.5).map { Entrance.pairing($0) }
        if attempt(advertised.filter { $0 != first && !usual.contains($0) }) { return }
        throw failure
    }

    private func connect(_ entrance: Entrance, to host: in_addr, pairing: OpaquePointer?) throws {
        var address = Self.socketAddress(host, port: entrance.port)
        let size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let error = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw -> UnsafeMutablePointer<IdeviceFfiError>? in
                switch entrance {
                case .pairing:
                    return tunnel_create_rppairing(raw, size, "Drift", pairing, nil, nil, &adapter, &handshake)
                case .services:
                    return tunnel_create_remotexpc(raw, size, "Drift", pairing, nil, nil, &adapter, &handshake)
                }
            }
        }
        try check(error) { .tunnel($0) }
    }

    private func mount(_ image: DeveloperImage, host: String) throws {
        defer { close() }
        try openTunnel(host: host)

        if image.isCryptex {
            var assets: OpaquePointer?
            try check(cryptex1_assets_load(image.folder.path, &assets)) { .image($0) }
            defer { if let assets { cryptex1_assets_free(assets) } }
            try check(cryptexd_install_ddi(adapter, handshake, assets, nil)) { .image($0) }
            return
        }

        let chipID = try readChipID()
        let dmg = try Data(contentsOf: image.file("Image.dmg"), options: .mappedIfSafe)
        let trust = try Data(contentsOf: image.file("Image.dmg.trustcache"))
        let manifest = try Data(contentsOf: image.file("BuildManifest.plist"))

        var mounter: OpaquePointer?
        try check(image_mounter_connect_rsd(adapter, handshake, &mounter)) { .image($0) }
        defer { if let mounter { image_mounter_free(mounter) } }

        let error = dmg.withUnsafeBytes { d in
            trust.withUnsafeBytes { t in
                manifest.withUnsafeBytes { m in
                    image_mounter_mount_personalized_rsd(
                        mounter, adapter, handshake,
                        d.bindMemory(to: UInt8.self).baseAddress, numericCast(d.count),
                        t.bindMemory(to: UInt8.self).baseAddress, numericCast(t.count),
                        m.bindMemory(to: UInt8.self).baseAddress, numericCast(m.count),
                        nil, chipID)
                }
            }
        }
        try check(error) { .image($0) }
    }

    private func readChipID() throws -> UInt64 {
        var lockdown: OpaquePointer?
        try check(lockdownd_connect_rsd(adapter, handshake, &lockdown)) { .image($0) }
        defer { if let lockdown { lockdownd_client_free(lockdown) } }

        var value: plist_t?
        try check(lockdownd_get_value(lockdown, "UniqueChipID", nil, &value)) { .image($0) }
        guard let value else { throw LinkError.image("The phone didn't report its chip ID.") }
        defer { plist_free(value) }
        var chipID: UInt64 = 0
        plist_get_uint_val(value, &chipID)
        guard chipID != 0 else { throw LinkError.image("The phone didn't report its chip ID.") }
        return chipID
    }

    /// Order matters: the simulation client borrows the server, which runs over the adapter.
    private func close() {
        if let simulation { location_simulation_free(simulation) }
        if let server { remote_server_free(server) }
        if let handshake { rsd_handshake_free(handshake) }
        if let adapter { adapter_free(adapter) }
        simulation = nil
        server = nil
        handshake = nil
        adapter = nil
    }

    // MARK: Helpers

    private func run(_ work: @escaping () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }

    private func check(_ error: UnsafeMutablePointer<IdeviceFfiError>?, _ wrap: (String) -> LinkError) throws {
        if let error { throw wrap(Self.consume(error)) }
    }

    private static func consume(_ error: UnsafeMutablePointer<IdeviceFfiError>) -> String {
        defer { idevice_error_free(error) }
        let code = error.pointee.code
        guard let message = error.pointee.message else { return "(code \(code))" }
        return "\(String(cString: message)) (code \(code))"
    }

    private static func socketAddress(_ host: in_addr, port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        address.sin_addr = host
        return address
    }

    private enum Probe { case open, refused, silent }

    /// A quick TCP check, because the library call can block for over a minute when nothing answers.
    private static func probe(_ host: in_addr, port: UInt16, milliseconds: Int32) -> Probe {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return .silent }
        defer { Darwin.close(descriptor) }
        _ = fcntl(descriptor, F_SETFL, O_NONBLOCK)

        var target = socketAddress(host, port: port)
        let result = withUnsafePointer(to: &target) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if result == 0 { return .open }
        if errno == ECONNREFUSED { return .refused }
        guard errno == EINPROGRESS else {
            usleep(300_000) // No route yet. Don't let the caller's retry loop spin.
            return .silent
        }

        var poller = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
        guard poll(&poller, 1, milliseconds) == 1 else { return .silent }
        var status: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &status, &length) == 0 else { return .silent }
        if status == 0 { return .open }
        return status == ECONNREFUSED ? .refused : .silent
    }
}
