import AppKit
import Combine
import Foundation
import ServiceManagement

struct EQPreset: Codable, Identifiable, Hashable {
    var name: String
    var gains: [Float]
    var id: String { name }

    static let builtIn: [EQPreset] = [
        EQPreset(name: "Flat", gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        EQPreset(name: "Bass Boost", gains: [6, 5, 4, 2, 0, 0, 0, 0, 0, 0]),
        EQPreset(name: "Bass Reducer", gains: [-6, -5, -4, -2, 0, 0, 0, 0, 0, 0]),
        EQPreset(name: "Treble Boost", gains: [0, 0, 0, 0, 0, 1, 2, 4, 5, 6]),
        EQPreset(name: "Vokal", gains: [-2, -2, -1, 1, 3, 4, 3, 1, 0, -1]),
        EQPreset(name: "Podcast", gains: [-4, -3, -1, 1, 3, 4, 4, 2, 0, -2]),
        EQPreset(name: "Pop", gains: [-1, 1, 3, 4, 3, 0, -1, -1, 1, 2]),
        EQPreset(name: "Rock", gains: [5, 4, 2, 0, -1, -1, 1, 3, 4, 5]),
        EQPreset(name: "Jazz", gains: [3, 2, 1, 2, -1, -1, 0, 1, 2, 3]),
        EQPreset(name: "Klasik", gains: [4, 3, 2, 1, -1, -1, 0, 2, 3, 4]),
        EQPreset(name: "Elektronik", gains: [5, 4, 1, 0, -2, 1, 0, 1, 4, 5])
    ]
}

/// State aplikasi: nilai slider, preset, dan sambungan ke engine audio.
final class EqualizerModel: ObservableObject {
    let engine = AudioTapEngine()
    let updates = UpdateChecker()
    let installer = UpdateInstaller()

    @Published var gains: [Float] {
        didSet {
            if isAutoPreampOn { applyAutoPreamp() }
            pushToEngine()
            if !isApplyingPreset { presetName = matchingPresetName() }
            save()
        }
    }

    @Published var preamp: Float {
        didSet { pushToEngine(); save() }
    }

    /// Kalau aktif, preamp ikut menyesuaikan setiap kali slider band berubah.
    @Published var isAutoPreampOn: Bool {
        didSet {
            guard isAutoPreampOn != oldValue else { return }
            if isAutoPreampOn { applyAutoPreamp() }
            save()
        }
    }

    @Published private(set) var presetName: String

    @Published private(set) var customPresets: [EQPreset]

    @Published var isOn: Bool {
        didSet {
            guard isOn != oldValue else { return }
            if isOn {
                engine.start { [weak self] isRunning in
                    // Kalau gagal menyala, kembalikan toggle ke posisi mati.
                    if !isRunning { self?.isOn = false }
                }
            } else {
                engine.stop()
            }
            save()
        }
    }

    @Published var launchAtLogin: Bool {
        didSet {
            guard launchAtLogin != oldValue else { return }
            do {
                if launchAtLogin {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                NSLog("MacEqualizer: gagal mengubah launch at login: \(error)")
            }
        }
    }

    private var isApplyingPreset = false
    private var sampleRateObserver: AnyCancellable?
    private let defaults = UserDefaults.standard

    private enum Key {
        static let gains = "gains"
        static let preamp = "preamp"
        static let isOn = "isOn"
        static let autoPreamp = "autoPreamp"
        static let customPresets = "customPresets"
    }

    init() {
        let bandCount = EQBands.frequencies.count
        let savedGains = (defaults.array(forKey: Key.gains) as? [Double])?.map { Float($0) }
        let gains = (savedGains?.count == bandCount) ? savedGains! : Array(repeating: 0, count: bandCount)
        self.gains = gains
        let autoPreampOn = defaults.bool(forKey: Key.autoPreamp)
        self.isAutoPreampOn = autoPreampOn
        self.preamp = autoPreampOn ? Self.autoPreampValue(for: gains, sampleRate: engine.sampleRate)
                                   : Float(defaults.double(forKey: Key.preamp))
        self.isOn = defaults.object(forKey: Key.isOn) as? Bool ?? true
        self.launchAtLogin = SMAppService.mainApp.status == .enabled

        if let data = defaults.data(forKey: Key.customPresets),
           let presets = try? JSONDecoder().decode([EQPreset].self, from: data) {
            self.customPresets = presets
        } else {
            self.customPresets = []
        }
        self.presetName = ""
        self.presetName = matchingPresetName()

        pushToEngine()
        startEngineIfOn()

        // Ganti perangkat output bisa mengubah sample rate, yang sedikit menggeser kurva filter.
        // @Published memancarkan nilai sebelum properti diisi, jadi tunggu satu putaran main queue
        // supaya engine.sampleRate sudah berisi nilai baru saat dihitung.
        // Nilai pertama tidak dibuang: preamp awal di atas dihitung sebelum engine menyala
        // (masih 48 kHz default), jadi perlu dikoreksi dengan sample rate perangkat sebenarnya.
        sampleRateObserver = engine.$sampleRate
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.isAutoPreampOn else { return }
                self.applyAutoPreamp()
            }
    }

    var allPresets: [EQPreset] { EQPreset.builtIn + customPresets }

    func isCustom(_ name: String) -> Bool { customPresets.contains { $0.name == name } }

    func applyPreset(_ preset: EQPreset) {
        isApplyingPreset = true
        gains = preset.gains
        presetName = preset.name
        isApplyingPreset = false
    }

    func saveCustomPreset(named rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !EQPreset.builtIn.contains(where: { $0.name == name }) else { return }
        customPresets.removeAll { $0.name == name }
        customPresets.append(EQPreset(name: name, gains: gains))
        presetName = name
        save()
    }

    func deleteCustomPreset(named name: String) {
        customPresets.removeAll { $0.name == name }
        presetName = matchingPresetName()
        save()
    }

    func reset() {
        applyPreset(EQPreset.builtIn[0])
        preamp = 0
    }

    /// Turunkan preamp sebesar puncak respons EQ gabungan supaya suara tidak pecah.
    /// Band berdekatan yang sama-sama dinaikkan bisa saling menumpuk melebihi gain slider-nya,
    /// jadi yang dipakai adalah kurva respons sebenarnya, bukan gain slider tertinggi.
    private static func autoPreampValue(for gains: [Float], sampleRate: Double) -> Float {
        let peak = EQResponse.peakGainDB(gains: gains, sampleRate: sampleRate)
        guard peak > 0.05 else { return 0 }
        // Bulatkan ke atas per 0,1 dB supaya selalu sedikit lebih aman.
        return -Float((peak * 10).rounded(.up) / 10)
    }

    private func applyAutoPreamp() {
        let target = Self.autoPreampValue(for: gains, sampleRate: engine.sampleRate)
        if preamp != target { preamp = target }
    }

    func openPrivacySettings() {
        let urls = [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture",
            "x-apple.systempreferences:com.apple.preference.security?Privacy"
        ]
        for string in urls {
            if let url = URL(string: string), NSWorkspace.shared.open(url) { return }
        }
    }

    func shutdown() {
        engine.shutdown()
    }

    func installUpdate() {
        guard let version = updates.newVersion else { return }
        installer.install(version: version,
                          stopAudio: { [weak self] in self?.shutdown() },
                          resumeAudio: { [weak self] in self?.startEngineIfOn() })
    }

    // MARK: - Private

    private func startEngineIfOn() {
        guard isOn else { return }
        engine.start { [weak self] isRunning in
            guard let self, !isRunning else { return }
            self.isOn = false
            // Pilihan pengguna tetap "nyala", supaya dicoba lagi saat app dibuka berikutnya.
            self.defaults.set(true, forKey: Key.isOn)
        }
    }

    private func pushToEngine() {
        engine.apply(gains: gains, preampDB: preamp)
    }

    private func matchingPresetName() -> String {
        allPresets.first { $0.gains == gains }?.name ?? ""
    }

    private func save() {
        defaults.set(gains.map { Double($0) }, forKey: Key.gains)
        defaults.set(Double(preamp), forKey: Key.preamp)
        defaults.set(isOn, forKey: Key.isOn)
        defaults.set(isAutoPreampOn, forKey: Key.autoPreamp)
        if let data = try? JSONEncoder().encode(customPresets) {
            defaults.set(data, forKey: Key.customPresets)
        }
    }
}
