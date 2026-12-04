import AudioToolbox
import CoreAudio
import Foundation

/// Menangkap semua audio sistem lewat Core Audio Process Tap (macOS 14.2+),
/// lalu memutarnya kembali ke output default setelah diproses EQ.
///
/// Alurnya:
/// 1. Process tap global (kecuali proses ini) dengan mode "muted when tapped",
///    jadi suara asli dibisukan selama aplikasi ini memproses.
/// 2. Aggregate device privat berisi tap (input) + speaker default (output).
/// 3. IO proc di aggregate device: input tap -> EQProcessor -> output speaker.
final class AudioTapEngine: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var outputName = "-"
    @Published private(set) var lastError: String?

    let processor = EQProcessor(bandCount: EQBands.frequencies.count)

    /// Sample rate perangkat output aktif. Berubah saat engine dinyalakan ulang (mis. ganti ke AirPods).
    @Published private(set) var sampleRate: Double = 48_000

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private let ioQueue = DispatchQueue(label: "id.ahmadrio.MacEqualizer.io", qos: .userInteractive)

    private var gains: [Float] = Array(repeating: 0, count: EQBands.frequencies.count)
    private var preampDB: Float = 0

    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var restartWork: DispatchWorkItem?

    init() {
        refreshOutputName()
        installDefaultDeviceListener()
    }

    deinit {
        removeDefaultDeviceListener()
        teardown()
    }

    // MARK: - Parameter EQ

    func apply(gains: [Float], preampDB: Float) {
        self.gains = gains
        self.preampDB = preampDB
        processor.update(gains: gains, preampDB: preampDB, sampleRate: sampleRate)
    }

    // MARK: - Start / stop

    func start() {
        guard !isRunning else { return }
        do {
            try startInternal()
            isRunning = true
            lastError = nil
        } catch {
            teardown()
            isRunning = false
            lastError = error.localizedDescription
        }
        refreshOutputName()
    }

    func stop() {
        teardown()
        isRunning = false
    }

    private func startInternal() throws {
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

        sampleRate = aggregateID.nominalSampleRate()
        processor.update(gains: gains, preampDB: preampDB, sampleRate: sampleRate)
        processor.requestReset()

        // 3. IO proc
        var newProcID: AudioDeviceIOProcID?
        try check(AudioDeviceCreateIOProcIDWithBlock(&newProcID, aggregateID, ioQueue,
                                                     Self.makeIOBlock(processor)),
                  "Membuat jalur audio")
        ioProcID = newProcID

        try check(AudioDeviceStart(aggregateID, ioProcID), "Menyalakan audio")
    }

    private static func makeIOBlock(_ processor: EQProcessor) -> AudioDeviceIOBlock {
        return { _, inputData, _, outputData, _ in
            processor.process(input: inputData, output: outputData)
        }
    }

    private func teardown() {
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

    // MARK: - Ganti perangkat output (mis. colok headphone / AirPods)

    private func refreshOutputName() {
        outputName = (try? AudioObjectID.defaultOutputDevice())?.deviceName() ?? "-"
    }

    private func installDefaultDeviceListener() {
        var address = AudioObjectID.address(kAudioHardwarePropertyDefaultOutputDevice)
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.scheduleRestart()
        }
        let status = AudioObjectAddPropertyListenerBlock(.systemObject, &address, DispatchQueue.main, listener)
        if status == noErr { deviceListener = listener }
    }

    private func removeDefaultDeviceListener() {
        guard let deviceListener else { return }
        var address = AudioObjectID.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectRemovePropertyListenerBlock(.systemObject, &address, DispatchQueue.main, deviceListener)
        self.deviceListener = nil
    }

    private func scheduleRestart() {
        restartWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.isRunning {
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
