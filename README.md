<p align="center"><img src="docs/AppIcon.png" width="160" alt="Icon MacEqualizer"></p>

# MacEqualizer

Equalizer 10 band gratis untuk macOS. Bekerja untuk **semua suara** di Mac (Spotify, YouTube, Zoom, game, dan lainnya) langsung dari menu bar, tanpa driver tambahan.

*Free 10-band system-wide equalizer for macOS, living in the menu bar. No extra audio driver needed.*

## Fitur / Features

- EQ 10 band (32 Hz – 16 kHz), ±12 dB, langkah 0,5 dB
- Preamp + opsi **Auto preamp**: preamp otomatis turun sebesar puncak kurva EQ (termasuk band berdekatan yang saling menumpuk) setiap slider, preset, atau perangkat output berubah, supaya suara tidak pecah
- 11 preset bawaan (Flat, Bass Boost, Vokal, Podcast, Rock, dll) dan preset buatan sendiri
- Otomatis pindah saat output berganti (speaker → headphone/AirPods)
- Opsi buka otomatis saat login
- Pengaturan tersimpan otomatis
- Pemberitahuan di panel saat ada versi baru, dan pembaruan satu klik

## Kebutuhan / Requirements

- macOS 26 Tahoe atau lebih baru (tampilan Liquid Glass). Untuk macOS 14.2 sampai 15, pakai [v1.0.1](https://github.com/ahmadrio/mac-equalizer/releases/tag/v1.0.1)
- Xcode 26 atau lebih baru untuk build

## Build

1. Buka `MacEqualizer.xcodeproj` di Xcode.
2. Pilih scheme **MacEqualizer**, lalu tekan **⌘R**.
3. Ikon slider muncul di menu bar. Saat pertama dinyalakan, macOS meminta izin **System Audio Recording**. Pilih **Allow**.

### Tanpa Xcode (hanya Command Line Tools)

```sh
./scripts/build.sh          # build ke build/Debug/MacEqualizer.app
./scripts/build.sh --run    # tutup app yang berjalan, build, lalu buka
./scripts/build.sh --release  # build universal (Apple Silicon + Intel) + zip untuk GitHub release
```

Versi app diambil dari `MARKETING_VERSION` dan `CURRENT_PROJECT_VERSION` di `MacEqualizer.xcodeproj`, jadi untuk rilis baru cukup ubah dua nilai itu. Hasil `--release` ada di `build/Release/MacEqualizer-<versi>.zip` beserta SHA-256-nya.

Icon aplikasi digambar oleh `scripts/make-icon.swift`. Setelah mengubahnya, jalankan `./scripts/make-icon.sh` untuk membuat ulang `Resources/AppIcon.icns` dan `docs/AppIcon.png`.

Script ini memakai `swiftc` dan sertifikat lokal "MacEqualizer Signing". Kalau sertifikat itu tidak ada, script memakai tanda tangan ad-hoc, jadi macOS bisa meminta izin audio lagi setiap kali app di-build ulang.

Kalau izin tidak sengaja ditolak: buka **System Settings → Privacy & Security → Screen & System Audio Recording**, lalu aktifkan MacEqualizer di bagian *System Audio Recording Only*.

## Cara kerja / How it works

1. Membuat *process tap* global (semua aplikasi kecuali MacEqualizer) dengan mode *muted when tapped*, jadi suara asli dibisukan selama EQ berjalan.
2. Membuat *aggregate device* privat berisi tap tersebut + perangkat output default.
3. Di IO proc, audio dari tap dilewatkan ke 10 filter biquad peaking (RBJ cookbook), lalu dikirim ke speaker.

Saat EQ dimatikan atau aplikasi ditutup, tap dihapus dan suara kembali normal.

## Catatan / Notes

- Latensi bertambah sedikit (beberapa milidetik). Untuk musik dan video tidak terasa.
- Audio hanya diproses di memori, tidak pernah direkam atau dikirim ke mana pun.
- Sekali sehari aplikasi mengecek nomor versi terbaru di GitHub. Pengaturan Anda tidak ikut dikirim.
- Pembaruan hanya diunduh dan dipasang setelah Anda menekan tombolnya, dan hanya kalau tanda tangannya sama dengan aplikasi yang sudah terpasang.

## Lisensi / License

MIT © 2026 Ahmad Rio
