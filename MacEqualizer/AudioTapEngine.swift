import AudioToolbox
import CoreAudio
import Foundation
import os

/// Menangkap semua audio sistem lewat Core Audio Process Tap (macOS 14.2+),
/// lalu memutarnya kembali ke output default setelah diproses EQ.
///
/// Alurnya:
/// 1. Process tap global (kecuali proses ini) dengan mode "muted when tapped",
///    jadi suara asli dibisukan selama aplikasi ini memproses.
/// 2. Aggregate device privat berisi tap (input) + speaker default (output).
/// 3. IO proc di aggregate device: input tap -> EQProcessor -> output speaker.
///
/// Panggilan Core Audio bisa menunggu lama, misalnya selama dialog izin audio belum dijawab.
/// Karena itu semuanya berjalan berurutan di `controlQueue`, dan main thread hanya memegang
/// status untuk tampilan. API publik kelas ini dipanggil dari main thread.
final class AudioTapEngine: ObservableObject {
    @Published private(set) var isRunning = false
    /// Sedang menyambung ke audio, atau menunggu izin dari pengguna.
    @Published private(set) var isStarting = false
    @Published private(set) var outputName = "-"
    @Published private(set) var lastError: String?

    let processor = EQProcessor(bandCount: EQBands.frequencies.count)

    /// Sample rate perangkat output aktif. Berubah saat engine dinyalakan ulang (mis. ganti ke AirPods).
    @Published private(set) var sampleRate: Double = 48_000

    private let controlQueue = DispatchQueue(label: "id.ahmadrio.MacEqualizer.control", qos: .userInitiated)
    private let ioQueue = DispatchQueue(label: "id.ahmadrio.MacEqualizer.io", qos: .userInteractive)

    // Hanya disentuh di controlQueue.
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var idleTimer: DispatchSourceTimer?
    private var idleChecks = 0

    /// Mesin diistirahatkan setelah sekian kali pemeriksaan berturut-turut tanpa suara (30 detik).
    private static let idleChecksBeforeRest = 3
    private let idleCheckInterval: TimeInterval

    private struct Parameters {
        var gains: [Float] = Array(repeating: 0, count: EQBands.frequencies.count)
        var preampDB: Float = 0
        var sampleRate: Double = 48_000
    }

    /// Slider diubah di main thread, sample rate di controlQueue, jadi keduanya lewat lock ini.
    private let parameters = OSAllocatedUnfairLock(initialState: Parameters())

    // Hanya disentuh di main thread.
    /// Naik setiap start/stop, supaya hasil start yang sudah dibatalkan tidak dipakai.
    private var generation = 0
    private var restartWork: DispatchWorkItem?

    init(idleCheckInterval: TimeInterval = 10) {
        self.idleCheckInterval = idleCheckInterval
        installDefaultDeviceListener()
        refreshOutputName()
    }

    // MARK: - Parameter EQ

    func apply(gains: [Float], preampDB: Float) {
        updateProcessor {
            $0.gains = gains
            $0.preampDB = preampDB
        }
    }

    private func updateProcessor(_ change: (inout Parameters) -> Void) {
        parameters.withLockUnchecked { current in
            change(&current)
            processor.update(gains: current.gains, preampDB: current.preampDB, sampleRate: current.sampleRate)
        }
    }

    // MARK: - Start / stop

    /// `completion` dipanggil di main thread, kecuali kalau start ini keburu dibatalkan oleh `stop()`.
    func start(completion: ((_ isRunning: Bool) -> Void)? = nil) {
        guard !isRunning, !isStarting else { return }
        isStarting = true
        lastError = nil
        generation += 1
        let current = generation

        controlQueue.async { [self] in
            let result = Result { try startInternal() }
            if case .failure = result { teardown() }
            let name = Self.currentOutputName()

            DispatchQueue.main.async { [self] in
                guard current == generation else { return }
                isStarting = false
                outputName = name
                switch result {
                case .success(let rate):
                    sampleRate = rate
                    isRunning = true
                case .failure(let error):
                    lastError = error.localizedDescription
                }
                completion?(isRunning)
            }
        }
    }

    func stop() {
        generation += 1
        isStarting = false
        isRunning = false
        controlQueue.async { [self] in teardown() }
    }

    /// Lepas tap sebelum aplikasi ditutup, supaya suara langsung kembali normal.
    /// Waktunya dibatasi: kalau Core Audio tidak menjawab, macOS sendiri yang membersihkan
    /// tap dan aggregate device privat begitu proses ini berakhir.
    func shutdown() {
        stop()
        let finished = DispatchSemaphore(value: 0)
        controlQueue.async { finished.signal() }
        _ = finished.wait(timeout: .now() + 1.5)
    }

    /// Mengembalikan sample rate perangkat yang dipakai.
    private func startInternal() throws -> Double {
        // Sentuh HAL dulu supaya proses ini punya "process object" yang bisa dikecualikan dari tap.
        let outputID = try AudioObjectID.defaultOutputDevice()
        let outputUID = try outputID.deviceUID()

        let ownProcess = AudioObjectID.currentProcessObject()
        let excluded: [AudioObjectID] = ownProcess.isValid ? [ownProcess] : []

        // 1. Process tap
        let tapDescription = CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
        tapDescription.uuid = UUID()
        tapDescription.name = "MacEqualizer Tap"
        tapDescription.isPrivate = true
        tapDescription.muteBehavior = .mutedWhenTapped

        var newTapID = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(tapDescription, &newTapID), "Membuat audio tap")
        tapID = newTapID

        // 2. Aggregate device privat: tap + output default
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "MacEqualizer",
            kAudioAggregateDeviceUIDKey: "id.ahmadrio.MacEqualizer.aggregate.\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: outputUID]
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: tapDescription.uuid.uuidString
                ]
            ]
        ]

        var newAggregateID = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &newAggregateID),
                  "Membuat perangkat audio gabungan")
        aggregateID = newAggregateID

        let sampleRate = aggregateID.nominalSampleRate()
        updateProcessor { $0.sampleRate = sampleRate }
        processor.requestReset()

        // 3. IO proc
        var newProcID: AudioDeviceIOProcID?
        try check(AudioDeviceCreateIOProcIDWithBlock(&newProcID, aggregateID, ioQueue,
                                                     Self.makeIOBlock(processor)),
                  "Membuat jalur audio")
        ioProcID = newProcID

        try check(AudioDeviceStart(aggregateID, ioProcID), "Menyalakan audio")
        startIdleTimer()
        return sampleRate
    }

    private static func makeIOBlock(_ processor: EQProcessor) -> AudioDeviceIOBlock {
        return { _, inputData, _, outputData, _ in
            processor.process(input: inputData, output: outputData)
        }
    }

    private func teardown() {
        idleTimer?.cancel()
        idleTimer = nil
        if aggregateID.isValid {
            if let ioProcID {
                AudioDeviceStop(aggregateID, ioProcID)
                AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        ioProcID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)

        if tapID.isValid {
            AudioHardwareDestroyProcessTap(tapID)
        }
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    // MARK: - Istirahat saat hening

    /// Selama IO berjalan, Core Audio mencegah Mac tidur otomatis walaupun tidak ada suara.
    /// Karena itu IO dihentikan kalau tidak ada aplikasi lain yang sedang memutar audio.
    private func startIdleTimer() {
        idleChecks = 0
        let timer = DispatchSource.makeTimerSource(queue: controlQueue)
        timer.schedule(deadline: .now() + idleCheckInterval, repeating: idleCheckInterval,
                       leeway: .milliseconds(Int(idleCheckInterval * 200)))
        timer.setEventHandler { [weak self] in self?.restIfIdle() }
        timer.resume()
        idleTimer = timer
    }

    private func restIfIdle() {
        idleChecks = isIdle() ? idleChecks + 1 : 0
        guard idleChecks >= Self.idleChecksBeforeRest else { return }
        idleChecks = 0

        // Dengan TapAutoStart, start di sini tidak langsung menjalankan IO,
        // tetapi menunggu aplikasi berikutnya yang memutar audio.
        AudioDeviceStop(aggregateID, ioProcID)
        guard AudioDeviceStart(aggregateID, ioProcID) != noErr else { return }
        DispatchQueue.main.async { [self] in
            guard isRunning else { return }
            stop()
            start()
        }
    }

    /// IO masih berjalan, padahal tidak ada aplikasi lain yang memutar audio.
    /// Kalau daftar proses gagal dibaca, anggap masih ada suara supaya audio tidak terputus.
    private func isIdle() -> Bool {
        let ownProcess = AudioObjectID.currentProcessObject()
        guard ownProcess.isRunningOutput(), let processes = try? AudioObjectID.processObjects() else { return false }
        return !processes.contains { $0 != ownProcess && $0.isRunningOutput() }
    }

    // MARK: - Ganti perangkat output (mis. colok headphone / AirPods)

    private static func currentOutputName() -> String {
        (try? AudioObjectID.defaultOutputDevice())?.deviceName() ?? "-"
    }

    private func refreshOutputName() {
        controlQueue.async { [weak self] in
            let name = Self.currentOutputName()
            DispatchQueue.main.async { self?.outputName = name }
        }
    }

    /// Engine hidup selama aplikasi berjalan, jadi listener ini tidak perlu dilepas.
    private func installDefaultDeviceListener() {
        controlQueue.async { [weak self] in
            var address = AudioObjectID.address(kAudioHardwarePropertyDefaultOutputDevice)
            AudioObjectAddPropertyListenerBlock(.systemObject, &address, DispatchQueue.main) { _, _ in
                self?.scheduleRestart()
            }
        }
    }

    private func scheduleRestart() {
        restartWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.isRunning || self.isStarting {
                self.stop()
                self.start()
            } else {
                self.refreshOutputName()
            }
        }
        restartWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }
}
