import AppKit
import Combine
import Security

/// Memasang versi baru setelah pengguna menekan tombol: unduh, periksa, tukar, lalu buka lagi.
/// Kalau ada langkah yang gagal, app lama tetap terpasang. API kelas ini dipanggil dari main thread.
final class UpdateInstaller: ObservableObject {
    enum State { case idle, installing, failed }

    enum Failure: Error {
        case folderNotWritable, downloadFailed, extractFailed, untrustedApp, wrongVersion, swapFailed(Int32)
    }

    @Published private(set) var state = State.idle

    private let appURL: URL
    private let download: (_ version: String) async throws -> URL
    private let launch: (URL) async throws -> Void
    private let quit: () -> Void

    init(appURL: URL = Bundle.main.bundleURL,
         download: @escaping (_ version: String) async throws -> URL = UpdateInstaller.downloadRelease,
         launch: @escaping (URL) async throws -> Void = UpdateInstaller.launchNewInstance,
         quit: @escaping () -> Void = { NSApplication.shared.terminate(nil) }) {
        self.appURL = appURL
        self.download = download
        self.launch = launch
        self.quit = quit
    }

    /// `stopAudio` dipanggil tepat sebelum app ditukar, `resumeAudio` hanya kalau penukaran gagal.
    func install(version: String, stopAudio: @escaping () -> Void, resumeAudio: @escaping () -> Void) {
        guard state != .installing else { return }
        state = .installing
        Task { @MainActor in
            do {
                try await replaceApp(version: version, stopAudio: stopAudio, resumeAudio: resumeAudio)
                quit()
            } catch {
                NSLog("MacEqualizer: gagal memasang versi \(version): \(error)")
                state = .failed
            }
        }
    }

    @MainActor
    private func replaceApp(version: String, stopAudio: () -> Void, resumeAudio: () -> Void) async throws {
        let files = FileManager.default
        // Tidak bisa ditulis juga berarti app dibuka langsung dari folder Downloads (App Translocation).
        guard files.isWritableFile(atPath: appURL.deletingLastPathComponent().path) else {
            throw Failure.folderNotWritable
        }
        // Folder sementara di volume yang sama, syarat supaya app bisa ditukar dalam satu langkah.
        let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                   appropriateFor: appURL, create: true)
        defer { try? files.removeItem(at: folder) }

        let zip = try await download(version)
        defer { try? files.removeItem(at: zip) }
        let newApp = try await Self.extractApp(from: zip, into: folder)
        try await Self.verify(newApp, version: version)

        stopAudio()
        do {
            try Self.swap(appURL, newApp)
            do {
                try await launch(appURL)
            } catch {
                try Self.swap(appURL, newApp)
                throw error
            }
        } catch {
            resumeAudio()
            throw error
        }
    }

    // MARK: - Langkah pemasangan

    static func downloadRelease(version: String) async throws -> URL {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 10 * 60
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        let base = "https://github.com/ahmadrio/mac-equalizer/releases/download"
        guard let url = URL(string: "\(base)/v\(version)/MacEqualizer-\(version).zip") else {
            throw Failure.downloadFailed
        }
        let (file, response) = try await session.download(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.downloadFailed }
        return file
    }

    private static func extractApp(from zip: URL, into folder: URL) async throws -> URL {
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zip.path, folder.path]
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            ditto.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try ditto.run()
            } catch {
                ditto.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
        let app = folder.appendingPathComponent("MacEqualizer.app", isDirectory: true)
        // Harus folder sungguhan: symlink akan menunjuk ke folder sementara yang segera dihapus.
        let type = try? FileManager.default.attributesOfItem(atPath: app.path)[.type] as? FileAttributeType
        guard status == 0, type == .typeDirectory else { throw Failure.extractFailed }
        return app
    }

    /// App baru harus ditandatangani sertifikat yang sama dengan app yang sedang berjalan.
    /// Ini yang menahan app palsu, sekalipun akun GitHub atau unduhannya disusupi.
    private static func verify(_ app: URL, version: String) async throws {
        var ownCode: SecCode?
        var ownStaticCode: SecStaticCode?
        var requirement: SecRequirement?
        var newCode: SecStaticCode?
        guard SecCodeCopySelf([], &ownCode) == errSecSuccess, let ownCode,
              SecCodeCopyStaticCode(ownCode, [], &ownStaticCode) == errSecSuccess, let ownStaticCode,
              SecCodeCopyDesignatedRequirement(ownStaticCode, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCreateWithPath(app as CFURL, [], &newCode) == errSecSuccess, let newCode
        else { throw Failure.untrustedApp }

        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode
                                       | kSecCSStrictValidate | kSecCSRestrictSymlinks)
        guard SecStaticCodeCheckValidity(newCode, flags, requirement) == errSecSuccess else {
            throw Failure.untrustedApp
        }

        // Rilis lama juga bertanda tangan sah, jadi nomor versinya dicocokkan supaya tidak bisa diselipkan.
        let plist = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        let info = try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any]
        guard info?["CFBundleShortVersionString"] as? String == version else { throw Failure.wrongVersion }
    }

    /// Menukar dua app dalam satu langkah, jadi tidak pernah ada saat app-nya hilang atau setengah jadi.
    private static func swap(_ first: URL, _ second: URL) throws {
        guard renamex_np(first.path, second.path, UInt32(RENAME_SWAP)) == 0 else {
            throw Failure.swapFailed(errno)
        }
    }

    static func launchNewInstance(of app: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = false
        _ = try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
    }
}
