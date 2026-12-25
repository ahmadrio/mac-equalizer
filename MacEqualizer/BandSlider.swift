import AppKit
import SwiftUI

/// Slider vertikal bawaan macOS (Liquid Glass) dengan isi yang dimulai dari titik 0 dB.
/// SwiftUI belum punya slider vertikal, jadi NSSlider dibungkus di sini.
/// Klik dua kali untuk kembali ke 0, tombol panah untuk naik/turun satu langkah.
struct BandSlider: NSViewRepresentable {
    @Binding var value: Float
    let range: ClosedRange<Float>
    let label: String
    let valueDescription: String

    func makeCoordinator() -> Coordinator { Coordinator(value: $value) }

    func makeNSView(context: Context) -> SteppedSlider {
        let slider = SteppedSlider()
        slider.isVertical = true
        slider.minValue = Double(range.lowerBound)
        slider.maxValue = Double(range.upperBound)
        slider.neutralValue = 0
        slider.tintProminence = .primary
        slider.isContinuous = true
        slider.target = context.coordinator
        slider.action = #selector(Coordinator.valueChanged(_:))
        slider.setAccessibilityLabel(label)
        return slider
    }

    func updateNSView(_ slider: SteppedSlider, context: Context) {
        context.coordinator.value = $value
        slider.isEnabled = context.environment.isEnabled
        // Nilai dari model tidak dibulatkan: Auto preamp memakai kelipatan 0,1 dB.
        if slider.floatValue != value { slider.show(Double(value)) }
        slider.setAccessibilityValueDescription(valueDescription)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SteppedSlider, context: Context) -> CGSize? {
        CGSize(width: nsView.intrinsicContentSize.width, height: proposal.height ?? 160)
    }

    final class Coordinator: NSObject {
        var value: Binding<Float>

        init(value: Binding<Float>) { self.value = value }

        @objc func valueChanged(_ slider: SteppedSlider) {
            slider.snapToStep()
            if value.wrappedValue != slider.floatValue { value.wrappedValue = slider.floatValue }
        }
    }
}

/// NSSlider dengan langkah tetap 0,5 dB untuk mouse, keyboard, dan VoiceOver.
final class SteppedSlider: NSSlider {
    private let step = 0.5
    /// Nilai yang seharusnya tampil. Lihat updateCell(_:).
    private var shownValue = 0.0
    private var isDragging = false
    private var releaseTime = -TimeInterval.infinity

    func show(_ newValue: Double) {
        // Dicatat lebih dulu, karena mengubah doubleValue langsung memanggil updateCell(_:).
        shownValue = min(max(newValue, minValue), maxValue)
        doubleValue = shownValue
    }

    func snapToStep() {
        show((doubleValue / step).rounded() * step)
    }

    /// Sekitar 0,2 detik setelah mouse dilepas, di akhir animasi kaca pada knob, NSSlider
    /// menaruh kembali posisi mouse mentah tanpa mengirim action. Tanpa koreksi ini, knob
    /// bisa berbeda dari nilai EQ setelah klik dua kali, tombol panah, atau ganti preset.
    override func updateCell(_ cell: NSCell) {
        let justReleased = !isDragging && ProcessInfo.processInfo.systemUptime - releaseTime < 1
        if justReleased, doubleValue != shownValue { doubleValue = shownValue }
        super.updateCell(cell)
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        // macOS tidak memberi fokus ke slider saat diklik. Dengan ini, setelah klik
        // nilainya bisa disetel halus lewat tombol panah.
        window?.makeFirstResponder(self)
        if event.clickCount == 2 {
            set(neutralValue)
        } else {
            isDragging = true
            super.mouseDown(with: event)
            isDragging = false
            releaseTime = ProcessInfo.processInfo.systemUptime
        }
    }

    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .upArrow, .rightArrow: set(doubleValue + step)
        case .downArrow, .leftArrow: set(doubleValue - step)
        default: super.keyDown(with: event)
        }
    }

    override func accessibilityPerformIncrement() -> Bool {
        set(doubleValue + step)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        set(doubleValue - step)
        return true
    }

    private func set(_ newValue: Double) {
        guard isEnabled else { return }
        show(newValue)
        sendAction(action, to: target)
    }
}
