# Tulis untuk iOS

Versi iPhone dan iPad dari [Tulis](https://github.com/Fadhil-Sabar/tulis), aplikasi catatan tulisan tangan yang offline. Ditulis dengan Swift, SwiftUI, dan PencilKit.

## Fitur

- Beranda dengan pencarian, filter, folder bertingkat, dan sampah.
- Kanvas tak hingga dengan peta mini atau buku potret dan lanskap yang bisa digulir vertikal. Ketuk nomor halaman untuk berpindah lewat daftar halaman. Undo dan redo tetap tersedia saat berpindah halaman.
- Pena, spidol, stabilo, penghapus, geser, undo/redo, dan simpan otomatis. Ketuk alat aktif untuk mengatur warna dan ketebalan.
- Ketuk **Teks dan gambar** di editor untuk menambah, memindah, mengubah ukuran, atau menghapus objek pada halaman aktif. Gambar dari Files juga bisa diputar.
- Kertas polos, titik, kotak-kotak, dan bergaris.
- Impor dan ekspor arsip `.tulis`. Impor membuat salinan di folder aktif. Halaman v2 dan v3 didukung, termasuk tampilan teks dan gambar dari Android. Halaman v1 perlu dikonversi di Android.
- Ekspor PDF seluruh catatan dan PNG halaman terakhir yang dibuka.

## Obsidian

Buka **Cadangan vault** dari beranda, pilih **Pilih folder vault**, lalu pilih folder utama vault di Files. Tulis memeriksa perubahan saat kembali aktif, setelah editor ditutup, dan setelah perubahan di beranda. Pilih **Cadangkan sekarang** untuk memicu pemeriksaan langsung.

Arsip berada di `Tulis/_data/`, gambar di `Tulis/_assets/`, dan Markdown di `Tulis/`. Tulis memperbarui bagian antara `%% tulis:begin %%` dan `%% tulis:end %%`. Simpan tulisan tambahan di luar blok itu. Untuk menerbitkan satu catatan secara manual, pilih **Terbitkan ke vault Obsidian** dari menu catatan.

Pilih **Pulihkan dari vault** untuk mengambil cadangan. Jika versi perangkat dan vault berbeda, buka pemberitahuan konflik. Pilih versi perangkat, versi vault, atau simpan keduanya. Saat memakai versi vault, salinan lokal sebelumnya masuk ke sampah dan bisa dipulihkan terpisah.

## Build di Linux

Proyek ini berupa paket SwiftPM yang dibangun dengan [xtool](https://xtool.sh), jadi tidak perlu Mac.

1. Pasang xtool lalu jalankan `xtool setup`. Langkah ini meminta `Xcode.xip` dari situs developer Apple untuk mengambil SDK iOS, dan login Apple ID (akun gratis cukup).
2. Colok iPhone, aktifkan Developer Mode (Settings → Privacy & Security).
3. Jalankan `xtool dev`.

Dengan Apple ID gratis, signing berlaku 7 hari. Setelah itu aplikasi perlu di-sign ulang. Data tetap aman selama aplikasinya tidak dihapus.

Panduan penyiapan khusus Fedora (paket DNF, udev, SELinux, dan pemecahan masalah) didokumentasikan di [docs/dev-fedora.md](docs/dev-fedora.md).

CI di runner macOS membangun aplikasi dan menjalankan XCTest di iPhone Simulator untuk memeriksa PencilKit, penyimpanan, PDF, dan PNG.

## Test

```
swift test
```

Perintah ini menjalankan test `TulisCore` di Linux dan macOS.

Untuk verifikasi lintas platform di Linux, jalankan `bash Tests/verify-linux.sh ../tulis`. Sesuaikan argumen terakhir dengan lokasi repo Android. Skrip memakai xtool, JDK 17, serta Kotlin dan org.json dari cache Gradle setelah menjalankan test Android.

Skrip menjalankan test Swift, memeriksa pertukaran arsip Kotlin ke Swift dan kembali ke Kotlin, membangun target simulator ARM64, memeriksa tipe kode XCTest, lalu membuat build rilis iOS tanpa signing. Linux tidak menjalankan simulator. Untuk menguji format file saja, jalankan `bash Tests/Interop/run.sh ../tulis`.

## Lisensi

[Apache-2.0](LICENSE)
