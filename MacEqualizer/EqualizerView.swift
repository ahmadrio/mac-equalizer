import SwiftUI

struct EqualizerView: View {
    @ObservedObject var model: EqualizerModel
    @ObservedObject var engine: AudioTapEngine

    @State private var isNamingPreset = false
    @State private var newPresetName = ""

    init(model: EqualizerModel) {
        self.model = model
        self.engine = model.engine
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            presetRow
            sliders
                .opacity(model.isOn ? 1 : 0.45)
            Divider()
            footer
        }
        .padding(16)
        .frame(width: 540)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Equalizer")
                    .font(.headline)
                statusText
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Toggle("Aktif", isOn: $model.isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .help(model.isOn ? "Matikan equalizer" : "Nyalakan equalizer")
        }
    }

    @ViewBuilder
    private var statusText: some View {
        if let error = engine.lastError {
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(error)
                Button("Cek izin") { model.openPrivacySettings() }
                    .buttonStyle(.link)
            }
        } else if engine.isRunning {
            Text("Output: \(engine.outputName)")
        } else {
            Text("Mati — suara diputar normal tanpa EQ")
        }
    }

    // MARK: - Preset

    private var presetRow: some View {
        HStack(spacing: 8) {
            if isNamingPreset {
                TextField("Nama preset", text: $newPresetName)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 200)
                    .onSubmit(savePreset)
                Button("Simpan", action: savePreset)
                    .disabled(newPresetName.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Batal") { isNamingPreset = false }
            } else {
                Menu(model.presetName.isEmpty ? "Manual" : model.presetName) {
                    Section("Bawaan") {
                        ForEach(EQPreset.builtIn) { preset in
                            Button(preset.name) { model.applyPreset(preset) }
                        }
                    }
                    if !model.customPresets.isEmpty {
                        Section("Preset saya") {
                            ForEach(model.customPresets) { preset in
                                Button(preset.name) { model.applyPreset(preset) }
                            }
                        }
                    }
                }
                .frame(maxWidth: 200)

                Button {
                    newPresetName = ""
                    isNamingPreset = true
                } label: {
                    Image(systemName: "square.and.arrow.down")
                }
                .help("Simpan pengaturan ini sebagai preset")

                if model.isCustom(model.presetName) {
                    Button {
                        model.deleteCustomPreset(named: model.presetName)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .help("Hapus preset \"\(model.presetName)\"")
                }
            }
            Spacer()
        }
    }

    private func savePreset() {
        model.saveCustomPreset(named: newPresetName)
        isNamingPreset = false
    }

    // MARK: - Slider

    private var sliders: some View {
        HStack(alignment: .top, spacing: 0) {
            BandColumn(title: "PRE", value: $model.preamp)
                .frame(width: 44)
                .disabled(model.isAutoPreampOn)
                .opacity(model.isAutoPreampOn ? 0.6 : 1)
                .help(model.isAutoPreampOn ? "Diatur otomatis. Matikan Auto preamp untuk mengatur manual." : "Preamp")
            Divider()
                .frame(height: 190)
                .padding(.horizontal, 6)
            ForEach(EQBands.frequencies.indices, id: \.self) { index in
                BandColumn(title: EQBands.labels[index], value: gainBinding(index))
                    .frame(maxWidth: .infinity)
            }
        }
        .disabled(!model.isOn)
    }

    private func gainBinding(_ index: Int) -> Binding<Float> {
        Binding(
            get: { model.gains[index] },
            set: { newValue in
                guard model.gains[index] != newValue else { return }
                model.gains[index] = newValue
            }
        )
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 10) {
            Button("Reset") { model.reset() }
                .help("Kembalikan semua band dan preamp ke 0 dB")
            Toggle("Auto preamp", isOn: $model.isAutoPreampOn)
                .toggleStyle(.checkbox)
                .help("Preamp otomatis turun sebesar band tertinggi setiap slider berubah, supaya suara tidak pecah")
            Spacer()
            Toggle("Buka saat login", isOn: $model.launchAtLogin)
                .toggleStyle(.checkbox)
            Button("Keluar") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
        }
        .controlSize(.small)
    }
}

/// Satu kolom band: nilai dB di atas, slider vertikal, label frekuensi di bawah.
private struct BandColumn: View {
    let title: String
    @Binding var value: Float

    var body: some View {
        VStack(spacing: 6) {
            Text(formatted)
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(value == 0 ? .secondary : .primary)
            VerticalSlider(value: $value, range: EQBands.gainRange)
                .frame(height: 160)
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
        }
    }

    private var formatted: String {
        if value == 0 { return "0" }
        let sign = value > 0 ? "+" : ""
        return value == value.rounded() ? "\(sign)\(Int(value))" : "\(sign)\(String(format: "%.1f", value))"
    }
}

/// Slider vertikal sederhana dengan langkah 0,5 dB. Klik dua kali untuk kembali ke 0.
private struct VerticalSlider: View {
    @Binding var value: Float
    let range: ClosedRange<Float>

    private let knobSize: CGFloat = 14

    var body: some View {
        GeometryReader { geo in
            let height = geo.size.height - knobSize
            let span = range.upperBound - range.lowerBound
            let knobY = CGFloat((range.upperBound - value) / span) * height + knobSize / 2
            let zeroY = CGFloat((range.upperBound - 0) / span) * height + knobSize / 2

            ZStack(alignment: .top) {
                Capsule()
                    .fill(Color.secondary.opacity(0.2))
                    .frame(width: 4)
                    .padding(.vertical, knobSize / 2)

                Rectangle()
                    .fill(Color.accentColor)
                    .frame(width: 4, height: abs(knobY - zeroY))
                    .offset(y: min(knobY, zeroY))

                Rectangle()
                    .fill(Color.secondary.opacity(0.5))
                    .frame(width: 10, height: 1)
                    .offset(y: zeroY)

                Circle()
                    .fill(Color.white)
                    .overlay(Circle().stroke(Color.black.opacity(0.15), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
                    .frame(width: knobSize, height: knobSize)
                    .offset(y: knobY - knobSize / 2)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let y = min(max(drag.location.y - knobSize / 2, 0), height)
                        let raw = range.upperBound - Float(y / max(height, 1)) * span
                        value = ((raw * 2).rounded() / 2).clamped(to: range)
                    }
            )
            .simultaneousGesture(
                TapGesture(count: 2).onEnded { value = 0 }
            )
        }
    }
}

private extension Comparable {
    func clamped(to limits: ClosedRange<Self>) -> Self {
        min(max(self, limits.lowerBound), limits.upperBound)
    }
}
