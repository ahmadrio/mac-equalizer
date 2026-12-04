import CoreAudio
import Foundation

/// Error sederhana untuk panggilan Core Audio.
struct CoreAudioError: LocalizedError {
    let action: String
    let status: OSStatus

    var errorDescription: String? {
        "\(action) gagal (kode \(status))"
    }
}

@discardableResult
func check(_ status: OSStatus, _ action: String) throws -> OSStatus {
    guard status == noErr else { throw CoreAudioError(action: action, status: status) }
    return status
}

extension AudioObjectID {
    static let systemObject = AudioObjectID(kAudioObjectSystemObject)

    var isValid: Bool { self != AudioObjectID(kAudioObjectUnknown) }

    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    /// Perangkat output default (speaker, headphone, AirPods, dll).
    static func defaultOutputDevice() throws -> AudioDeviceID {
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        try check(AudioObjectGetPropertyData(systemObject, &address, 0, nil, &size, &deviceID),
                  "Membaca perangkat output")
        guard deviceID.isValid else { throw CoreAudioError(action: "Mencari perangkat output", status: -1) }
        return deviceID
    }

    /// Object ID Core Audio milik proses ini (dipakai agar tap tidak merekam suara aplikasi ini sendiri).
    static func currentProcessObject() -> AudioObjectID {
        var address = Self.address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = getpid()
        var objectID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(systemObject, &address,
                                                UInt32(MemoryLayout<pid_t>.size), &pid,
                                                &size, &objectID)
        return status == noErr ? objectID : AudioObjectID(kAudioObjectUnknown)
    }

    func readString(_ selector: AudioObjectPropertySelector) throws -> String {
        var address = Self.address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        try check(AudioObjectGetPropertyData(self, &address, 0, nil, &size, &value), "Membaca properti perangkat")
        guard let string = value?.takeRetainedValue() else {
            throw CoreAudioError(action: "Membaca properti perangkat", status: -1)
        }
        return string as String
    }

    func deviceUID() throws -> String { try readString(kAudioDevicePropertyDeviceUID) }

    func deviceName() -> String { (try? readString(kAudioObjectPropertyName)) ?? "Perangkat tidak dikenal" }

    func nominalSampleRate() -> Double {
        var address = Self.address(kAudioDevicePropertyNominalSampleRate)
        var rate = Float64(0)
        var size = UInt32(MemoryLayout<Float64>.size)
        let status = AudioObjectGetPropertyData(self, &address, 0, nil, &size, &rate)
        return (status == noErr && rate > 0) ? rate : 48_000
    }
}
