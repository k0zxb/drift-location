import Foundation

enum Storage {
    static func folder(_ name: String) throws -> URL {
        var url = URL.applicationSupportDirectory.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
        return url
    }
}

/// The pairing file grants developer access to this phone, so it stays in the app's private storage.
enum PairingFile {
    private static func url() throws -> URL {
        try Storage.folder("Pairing").appending(path: "pairing.plist")
    }

    static var existingPath: String? {
        guard let path = try? url().path, FileManager.default.fileExists(atPath: path) else { return nil }
        return path
    }

    static func install(from source: URL) throws {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: source)
        try DeviceLink.validatePairing(data)
        try data.write(to: url(), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func remove() throws {
        if existingPath != nil { try FileManager.default.removeItem(at: url()) }
    }
}

/// Apple's developer disk image. iOS 26.4 and later take it as a "cryptex"; earlier versions as a personalized image.
struct DeveloperImage {
    let folder: URL
    let isCryptex: Bool

    /// Pinned so the files can't change underneath the app.
    private static let source =
        "https://raw.githubusercontent.com/doronz88/DeveloperDiskImage/d35005adb77a9912fcacda65873cd7f08fb72f7f/PersonalizedImages"

    func file(_ name: String) -> URL { folder.appending(path: name) }

    static func prepare() async throws -> DeveloperImage {
        let cryptex = ProcessInfo.processInfo.isOperatingSystemAtLeast(
            OperatingSystemVersion(majorVersion: 26, minorVersion: 4, patchVersion: 0))
        let name = cryptex ? "Xcode_iOS_DDI_Cryptex" : "Xcode_iOS_DDI_Personalized"
        var files = ["BuildManifest.plist", "Image.dmg", "Image.dmg.trustcache"]
        if cryptex { files += ["Image.dmg.cryptex_info", "Image.dmg.root_hash"] }

        let image = DeveloperImage(folder: try Storage.folder(name), isCryptex: cryptex)
        for file in files where !FileManager.default.fileExists(atPath: image.file(file).path) {
            guard let url = URL(string: "\(source)/\(name)/\(file)") else { continue }
            do {
                let (temporary, response) = try await URLSession.shared.download(from: url)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                    throw LinkError.image("Download of \(file) failed.")
                }
                try FileManager.default.moveItem(at: temporary, to: image.file(file))
            } catch let error as LinkError {
                throw error
            } catch {
                throw LinkError.image(error.localizedDescription)
            }
        }
        return image
    }
}
