import CoreAudio
import Foundation
import os

/// Frekuensi tengah 10 band (Hz).
enum EQBands {
    static let frequencies: [Double] = [32, 64, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000]
    static let labels: [String] = ["32", "64", "125", "250", "500", "1K", "2K", "4K", "8K", "16K"]
    static let gainRange: ClosedRange<Float> = -12...12
    static let q: Double = 1.41 // kira-kira lebar 1 oktaf
}

/// Koefisien filter biquad (sudah dinormalisasi, a0 = 1).
struct BiquadCoefficients {
    var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0

    static let identity = BiquadCoefficients()

    /// Filter peaking EQ (rumus RBJ Audio EQ Cookbook).
    static func peaking(frequency: Double, gainDB: Double, q: Double, sampleRate: Double) -> BiquadCoefficients {
        guard sampleRate > 0, frequency < sampleRate * 0.45, abs(gainDB) >= 0.05 else { return .identity }
        let a = pow(10, gainDB / 40)
        let w0 = 2 * Double.pi * frequency / sampleRate
        let alpha = sin(w0) / (2 * q)
        let cosW0 = cos(w0)
        let a0 = 1 + alpha / a
        return BiquadCoefficients(
            b0: Float((1 + alpha * a) / a0),
            b1: Float((-2 * cosW0) / a0),
            b2: Float((1 - alpha * a) / a0),
            a1: Float((-2 * cosW0) / a0),
            a2: Float((1 - alpha / a) / a0)
        )
    }
}

extension BiquadCoefficients {
    /// Penguatan filter (dB) pada frekuensi tertentu, dari |H(e^jω)|.
    func magnitudeDB(at frequency: Double, sampleRate: Double) -> Double {
        let w = 2 * Double.pi * frequency / sampleRate
        let cos1 = cos(w), sin1 = sin(w)
        let cos2 = cos(2 * w), sin2 = sin(2 * w)
        let (b0, b1, b2) = (Double(self.b0), Double(self.b1), Double(self.b2))
        let (a1, a2) = (Double(self.a1), Double(self.a2))
        // z^-1 = cos(w) - j sin(w), z^-2 = cos(2w) - j sin(2w)
        let numRe = b0 + b1 * cos1 + b2 * cos2
        let numIm = -(b1 * sin1 + b2 * sin2)
        let denRe = 1 + a1 * cos1 + a2 * cos2
        let denIm = -(a1 * sin1 + a2 * sin2)
        let power = (numRe * numRe + numIm * numIm) / max(denRe * denRe + denIm * denIm, 1e-30)
        return 10 * log10(max(power, 1e-30))
    }
}

/// Respons frekuensi gabungan 10 band, untuk menghitung preamp otomatis.
enum EQResponse {
    /// Titik ukur: 20 Hz sampai 20 kHz dengan jarak logaritmik, ditambah frekuensi tengah tiap band.
    private static let probeFrequencies: [Double] = {
        let count = 600
        let low = log10(20.0), high = log10(20_000.0)
        let grid = (0..<count).map { pow(10, low + (high - low) * Double($0) / Double(count - 1)) }
        return (grid + EQBands.frequencies).sorted()
    }()

    /// Puncak penguatan (dB) dari semua band yang dirangkai, dengan filter yang sama seperti di thread audio.
    static func peakGainDB(gains: [Float], sampleRate: Double) -> Double {
        let filters = EQBands.frequencies.indices.map { index in
            BiquadCoefficients.peaking(frequency: EQBands.frequencies[index],
                                       gainDB: index < gains.count ? Double(gains[index]) : 0,
                                       q: EQBands.q, sampleRate: sampleRate)
        }
        let nyquistLimit = sampleRate * 0.5
        var peak = -Double.infinity
        for frequency in probeFrequencies where frequency < nyquistLimit {
            let total = filters.reduce(0) { $0 + $1.magnitudeDB(at: frequency, sampleRate: sampleRate) }
            peak = max(peak, total)
        }
        return peak.isFinite ? peak : 0
    }
}

/// Pemroses DSP yang dipanggil dari thread audio real-time.
/// Thread audio tidak boleh alokasi memori atau menunggu lock, jadi semua buffer
/// dialokasikan di awal dan parameter baru diambil dengan `trylock`.
final class EQProcessor {
    static let maxChannels = 16

    let bandCount: Int

    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private let pending: UnsafeMutablePointer<BiquadCoefficients>
    private var pendingPreamp: Float = 1
    private var hasPending = false
    private var resetRequested = false

    // Hanya disentuh oleh thread audio.
    private let active: UnsafeMutablePointer<BiquadCoefficients>
    private var activePreamp: Float = 1
    private let state: UnsafeMutablePointer<SIMD2<Float>> // z1, z2 per band per channel
    private let inPointers: UnsafeMutablePointer<UnsafeMutablePointer<Float>?>
    private let inStrides: UnsafeMutablePointer<Int>
    private let outPointers: UnsafeMutablePointer<UnsafeMutablePointer<Float>?>
    private let outStrides: UnsafeMutablePointer<Int>

    init(bandCount: Int) {
        self.bandCount = bandCount
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
        pending = .allocate(capacity: bandCount)
        pending.initialize(repeating: .identity, count: bandCount)
        active = .allocate(capacity: bandCount)
        active.initialize(repeating: .identity, count: bandCount)
        state = .allocate(capacity: bandCount * Self.maxChannels)
        state.initialize(repeating: .zero, count: bandCount * Self.maxChannels)
        inPointers = .allocate(capacity: Self.maxChannels)
        inPointers.initialize(repeating: nil, count: Self.maxChannels)
        inStrides = .allocate(capacity: Self.maxChannels)
        inStrides.initialize(repeating: 1, count: Self.maxChannels)
        outPointers = .allocate(capacity: Self.maxChannels)
        outPointers.initialize(repeating: nil, count: Self.maxChannels)
        outStrides = .allocate(capacity: Self.maxChannels)
        outStrides.initialize(repeating: 1, count: Self.maxChannels)
    }

    deinit {
        lock.deallocate()
        pending.deallocate()
        active.deallocate()
        state.deallocate()
        inPointers.deallocate()
        inStrides.deallocate()
        outPointers.deallocate()
        outStrides.deallocate()
    }

    /// Dipanggil dari main thread setiap kali slider berubah.
    func update(gains: [Float], preampDB: Float, sampleRate: Double) {
        os_unfair_lock_lock(lock)
        for index in 0..<bandCount {
            let gain = index < gains.count ? Double(gains[index]) : 0
            pending[index] = .peaking(frequency: EQBands.frequencies[index], gainDB: gain,
                                      q: EQBands.q, sampleRate: sampleRate)
        }
        pendingPreamp = powf(10, preampDB / 20)
        hasPending = true
        os_unfair_lock_unlock(lock)
    }

    /// Kosongkan memori filter (dipakai saat engine dinyalakan ulang).
    func requestReset() {
        os_unfair_lock_lock(lock)
        resetRequested = true
        hasPending = true
        os_unfair_lock_unlock(lock)
    }

    private func pullPendingParameters() {
        guard os_unfair_lock_trylock(lock) else { return }
        if hasPending {
            active.update(from: pending, count: bandCount)
            activePreamp = pendingPreamp
            if resetRequested {
                state.update(repeating: .zero, count: bandCount * Self.maxChannels)
                resetRequested = false
            }
            hasPending = false
        }
        os_unfair_lock_unlock(lock)
    }

    /// Thread audio: ambil suara dari tap (input), proses EQ, tulis ke speaker (output).
    func process(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>) {
        pullPendingParameters()

        let inList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outList = UnsafeMutableAudioBufferListPointer(output)

        var inCount = 0
        var inFrames = Int.max
        for buffer in inList {
            let channels = Int(buffer.mNumberChannels)
            guard channels > 0, let data = buffer.mData else { continue }
            inFrames = min(inFrames, Int(buffer.mDataByteSize) / (channels * MemoryLayout<Float>.size))
            let samples = data.assumingMemoryBound(to: Float.self)
            for channel in 0..<channels where inCount < Self.maxChannels {
                inPointers[inCount] = samples + channel
                inStrides[inCount] = channels
                inCount += 1
            }
        }
        if inCount == 0 { inFrames = 0 }

        var outCount = 0
        var outFrames = Int.max
        for buffer in outList {
            let channels = Int(buffer.mNumberChannels)
            guard channels > 0, let data = buffer.mData else { continue }
            outFrames = min(outFrames, Int(buffer.mDataByteSize) / (channels * MemoryLayout<Float>.size))
            let samples = data.assumingMemoryBound(to: Float.self)
            for channel in 0..<channels where outCount < Self.maxChannels {
                outPointers[outCount] = samples + channel
                outStrides[outCount] = channels
                outCount += 1
            }
        }
        guard outCount > 0, outFrames != Int.max else { return }

        let frames = min(inFrames, outFrames)
        let preamp = activePreamp

        for outChannel in 0..<outCount {
            guard let dst = outPointers[outChannel] else { continue }
            let dstStride = outStrides[outChannel]

            // Stereo ke stereo langsung; mono diduplikasi; channel lebih dari itu dibuat hening.
            let inChannel = outChannel < inCount ? outChannel : (inCount == 1 ? 0 : -1)
            guard inChannel >= 0, let src = inPointers[inChannel] else {
                for frame in 0..<outFrames { dst[frame * dstStride] = 0 }
                continue
            }
            let srcStride = inStrides[inChannel]
            let filterState = state + outChannel * bandCount

            for frame in 0..<frames {
                var x = src[frame * srcStride] * preamp
                for band in 0..<bandCount {
                    let c = active[band]
                    var z = filterState[band]
                    let y = c.b0 * x + z.x
                    z.x = c.b1 * x - c.a1 * y + z.y
                    z.y = c.b2 * x - c.a2 * y
                    filterState[band] = z
                    x = y
                }
                // Pengaman agar tidak pecah (clipping keras).
                dst[frame * dstStride] = min(1, max(-1, x))
            }
            if frames < outFrames {
                for frame in frames..<outFrames { dst[frame * dstStride] = 0 }
            }
        }
    }
}
