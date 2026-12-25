import Combine
import Foundation

/// Mengecek versi terbaru di GitHub sekali sehari, lalu memberi tahu lewat panel.
/// App tidak mengunduh atau memasang apa pun. API kelas ini dipanggil dari main thread.
final class UpdateChecker: ObservableObject {
    /// Halaman unduhan. Alamatnya tetap di sini, tidak diambil dari jawaban server.
    static let releasePage = URL(string: "https://github.com/ahmadrio/mac-equalizer/releases/latest")!

    /// Versi yang lebih baru dari app ini, atau nil kalau app sudah terbaru.
    @Published private(set) var newVersion: String?

    private static let checkInterval: TimeInterval = 24 * 60 * 60

    private enum Key {
        static let lastCheck = "updateLastCheck"
        static let latestTag = "updateLatestTag"
    }

    private let currentVersion: String
    private let defaults: UserDefaults
    private let fetch: () async throws -> Data
    private let scheduler = NSBackgroundActivityScheduler(identifier: "id.ahmadrio.MacEqualizer.update-check")
    private var isChecking = false

    init(currentVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
         defaults: UserDefaults = .standard,
         fetch: @escaping () async throws -> Data = UpdateChecker.fetchLatestRelease) {
        self.currentVersion = currentVersion
        self.defaults = defaults
        self.fetch = fetch
        // Hasil pengecekan terakhir langsung dipakai, dan hilang sendiri setelah app diperbarui.
        newVersion = newerVersion(fromTag: defaults.string(forKey: Key.latestTag))
    }

    /// Cek sekarang kalau sudah waktunya, lalu ulangi selama app berjalan.
    /// Jadwalnya lebih rapat dari sehari supaya pengecekan yang gagal cepat dicoba lagi.
    func start() {
        checkIfDue()
        scheduler.repeats = true
        scheduler.interval = Self.checkInterval / 4
        scheduler.schedule { [weak self] completion in
            DispatchQueue.main.async { self?.checkIfDue() }
            completion(.finished)
        }
    }

    func checkIfDue() {
        let lastCheck = defaults.object(forKey: Key.lastCheck) as? Date ?? .distantPast
        // abs: jam Mac yang pernah salah maju tidak boleh menghentikan pengecekan.
        guard !isChecking, abs(lastCheck.timeIntervalSinceNow) >= Self.checkInterval else { return }
        isChecking = true

        Task { @MainActor in
            defer { isChecking = false }
            // Gagal (mis. tidak ada internet) cukup diabaikan, nanti dicoba lagi.
            guard let data = try? await fetch(),
                  let release = try? JSONDecoder().decode(Release.self, from: data) else { return }
            defaults.set(Date(), forKey: Key.lastCheck)
            defaults.set(release.tag_name, forKey: Key.latestTag)
            newVersion = newerVersion(fromTag: release.tag_name)
        }
    }

    private struct Release: Decodable {
        let tag_name: String
    }

    /// "v1.10.0" menjadi "1.10.0" kalau lebih baru dari app ini.
    /// Tag dengan format lain ditolak, jadi teks sembarang dari server tidak pernah tampil di panel.
    private func newerVersion(fromTag tag: String?) -> String? {
        guard let match = tag?.wholeMatch(of: #/v?([0-9]{1,4}\.[0-9]{1,4}\.[0-9]{1,4})/#), !currentVersion.isEmpty
        else { return nil }
        let version = String(match.1)
        return version.compare(currentVersion, options: .numeric) == .orderedDescending ? version : nil
    }

    // MARK: - GitHub

    static func fetchLatestRelease() async throws -> Data {
        // Ephemeral: tanpa cookie dan cache.
        let configuration = URLSessionConfiguration.ephemeral
        // Saat app dibuka otomatis waktu login, Wi-Fi sering belum tersambung.
        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForResource = 10 * 60
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: URL(string: "https://api.github.com/repos/ahmadrio/mac-equalizer/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        // Wajib untuk API GitHub. Nilai bawaan ikut menyebut versi macOS, jadi diisi sendiri.
        request.setValue("MacEqualizer", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }
}
