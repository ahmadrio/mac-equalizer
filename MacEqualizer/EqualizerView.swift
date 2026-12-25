import SwiftUI

struct EqualizerView: View {
    @ObservedObject var model: EqualizerModel
    @ObservedObject var engine: AudioTapEngine
    @ObservedObject var updates: UpdateChecker
    @ObservedObject var installer: UpdateInstaller

    @State private var isNamingPreset = false
    @State private var newPresetName = ""
    @FocusState private var isNameFocused: Bool
    @Namespace private var glass

    init(model: EqualizerModel) {
        self.model = model
        self.engine = model.engine
        self.updates = model.updates
        self.installer = model.installer
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            presetRow
            sliders
            footer
        }
        .buttonBorderShape(.capsule)
        .padding(18)
        .frame(width: 560)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Equalizer")
                        .font(.headline)
                    Text(updates.currentVersion)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Versi \(updates.currentVersion)")
                }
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
        } else if engine.isStarting {
            ConnectingStatus()
        } else if engine.isRunning {
            Text("Output: \(engine.outputName)")
        } else {
            Text("Mati — suara diputar normal tanpa EQ")
        }
    }

    // MARK: - Preset

    /// Sama dengan tinggi tombol glass berukuran .large.
    private static let presetRowHeight: CGFloat = 28

    /// Semua glass di baris ini berbagi satu container supaya bisa menyatu dan berubah bentuk.
    private var presetRow: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                if isNamingPreset {
                    namingControls
                } else {
                    presetControls
                }
                Spacer(minLength: 0)
                // Kolom nama preset butuh tempatnya, jadi pemberitahuan ini disembunyikan dulu.
                if !isNamingPreset, let version = updates.newVersion {
                    updateButton(version)
                }
            }
            .controlSize(.large)
            // Tinggi tetap, supaya panel tidak bergeser saat berganti ke kolom nama.
            .frame(height: 30)
        }
    }

    @ViewBuilder
    private var presetControls: some View {
        Menu {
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
        } label: {
            HStack {
                Text(model.presetName.isEmpty ? "Manual" : model.presetName)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .imageScale(.small)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .frame(width: 200, height: Self.presetRowHeight)
            .contentShape(.capsule)
        }
        // Menu mengabaikan .buttonStyle(.glass) di macOS, jadi glass dipasang langsung.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .glassEffect(.regular.interactive(), in: .capsule)
        .glassEffectID("preset", in: glass)
        .help("Pilih preset")

        Button("Simpan preset", systemImage: "square.and.arrow.down") {
            newPresetName = ""
            setNaming(true)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .glassEffectID("save", in: glass)
        .help("Simpan pengaturan ini sebagai preset")

        if model.isCustom(model.presetName) {
            Button("Hapus preset", systemImage: "trash") {
                withAnimation { model.deleteCustomPreset(named: model.presetName) }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .glassEffectID("delete", in: glass)
            .help("Hapus preset \"\(model.presetName)\"")
        }
    }

    @ViewBuilder
    private var namingControls: some View {
        TextField("Nama preset", text: $newPresetName, prompt: Text(verbatim: ""))
            .textFieldStyle(.plain)
            // Petunjuk bawaan digambar terlalu tinggi saat kolom ini aktif, jadi digambar sendiri.
            .overlay(alignment: .leading) {
                if newPresetName.isEmpty {
                    Text("Nama preset")
                        .foregroundStyle(.placeholder)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .focused($isNameFocused)
            .onSubmit(savePreset)
            .onExitCommand { setNaming(false) }
            .padding(.horizontal, 12)
            .frame(width: 200, height: Self.presetRowHeight)
            .glassEffect(.regular.interactive(), in: .capsule)
            .glassEffectID("preset", in: glass)
        Button("Simpan", action: savePreset)
            .buttonStyle(.glassProminent)
            .disabled(trimmedPresetName.isEmpty)
            .glassEffectID("save", in: glass)
        Button("Batal") { setNaming(false) }
            .buttonStyle(.glass)
            .glassEffectID("delete", in: glass)
    }

    @ViewBuilder
    private func updateButton(_ version: String) -> some View {
        switch installer.state {
        case .idle:
            Button("Perbarui ke \(version)", systemImage: "arrow.down.circle") { model.installUpdate() }
                .buttonStyle(.glass)
                .help("Unduh dan pasang versi \(version). Aplikasi terbuka lagi sendiri, suara terputus sebentar.")
        case .installing:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Memperbarui…").foregroundStyle(.secondary)
            }
            .padding(.trailing, 4)
        case .failed:
            Button("Gagal, unduh manual", systemImage: "exclamationmark.triangle") {
                NSWorkspace.shared.open(UpdateChecker.releasePage)
            }
            .buttonStyle(.glass)
            .help("Versi \(version) tidak bisa dipasang otomatis. Buka halaman unduhan di GitHub.")
        }
    }

    private var trimmedPresetName: String {
        newPresetName.trimmingCharacters(in: .whitespaces)
    }

    private func setNaming(_ isNaming: Bool) {
        withAnimation { isNamingPreset = isNaming }
        isNameFocused = isNaming
    }

    private func savePreset() {
        guard !trimmedPresetName.isEmpty else { return }
        model.saveCustomPreset(named: newPresetName)
        setNaming(false)
    }

    // MARK: - Slider

    /// Area ini sengaja tanpa glass: slider sudah glass, dan latar polos menjaga angka tetap terbaca.
    private var sliders: some View {
        HStack(spacing: 8) {
            BandColumn(title: "PRE", label: "Preamp", value: $model.preamp)
                .frame(width: 48)
                .disabled(model.isAutoPreampOn)
                .help(model.isAutoPreampOn ? "Diatur otomatis. Matikan Auto preamp untuk mengatur manual." : "Preamp")
                .sliderGroup()
            HStack(spacing: 0) {
                ForEach(EQBands.frequencies.indices, id: \.self) { index in
                    BandColumn(
                        title: EQBands.labels[index],
                        label: "Band \(EQBands.labels[index]) Hz",
                        value: gainBinding(index)
                    )
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 4)
            .sliderGroup()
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
                .buttonStyle(.glass)
                .help("Kembalikan semua band dan preamp ke 0 dB")
            Toggle("Auto preamp", isOn: $model.isAutoPreampOn)
                .toggleStyle(.checkbox)
                .help("Preamp otomatis turun sebesar band tertinggi setiap slider berubah, supaya suara tidak pecah")
            Spacer()
            Toggle("Buka saat login", isOn: $model.launchAtLogin)
                .toggleStyle(.checkbox)
            Button("Keluar") { NSApplication.shared.terminate(nil) }
                .buttonStyle(.glass)
                .keyboardShortcut("q")
        }
    }
}

/// Status saat menyambung. Kalau lama, kemungkinan macOS sedang menunggu jawaban izin audio.
private struct ConnectingStatus: View {
    @State private var isSlow = false

    var body: some View {
        Text(isSlow ? "Masih menyambungkan. Kalau macOS meminta izin audio, pilih Allow." : "Menyambungkan ke audio…")
            .task {
                try? await Task.sleep(for: .seconds(1.5))
                isSlow = true
            }
    }
}

/// Satu kolom band: nilai dB di atas, slider vertikal, label frekuensi di bawah.
private struct BandColumn: View {
    let title: String
    let label: String
    @Binding var value: Float

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        VStack(spacing: 8) {
            Text(formatted)
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(value == 0 ? .secondary : .primary)
            BandSlider(value: $value, range: EQBands.gainRange, label: label, valueDescription: "\(formatted) dB")
                .frame(height: 160)
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .opacity(isEnabled ? 1 : 0.5)
    }

    private var formatted: String {
        if value == 0 { return "0" }
        let sign = value > 0 ? "+" : ""
        return value == value.rounded() ? "\(sign)\(Int(value))" : "\(sign)\(String(format: "%.1f", value))"
    }
}

private extension View {
    /// Kelompok slider dengan latar polos, pengganti garis pemisah.
    func sliderGroup() -> some View {
        padding(.vertical, 12)
            .background(.quinary, in: .rect(cornerRadius: 16))
    }
}
