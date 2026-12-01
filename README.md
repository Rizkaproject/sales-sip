# Laporan Sales SIP

Web laporan penjualan sales SIP: omset, profit, pencapaian target per sales dan per toko, serta cek stok real time. Data diambil otomatis dari Accurate Online.

## Cara kerja
- **Web** (`index.html`) dibuka lewat GitHub Pages. Login memakai Supabase Auth.
- **Supabase** menyimpan data dan menjaga hak akses:
  - Sales hanya melihat datanya sendiri, Manager Sales melihat semua, Admin bisa mengubah rumus dan mengundang pengguna.
  - Aturan ini dijaga di database (Row Level Security), bukan hanya di tampilan.
- **Penarik data** (`supabase/functions/accurate-sync`) berjalan terjadwal:
  - daftar faktur baru dicek tiap 30 menit,
  - rincian faktur ditarik tiap 30 detik,
  - master barang dan stok disegarkan tiap jam.
- **Cek stok** (`supabase/functions/accurate-stock`) mengambil stok satu barang langsung dari Accurate saat diklik.

## Rumus profit 2026
Profit = Penjualan − HPP. HPP = HPP rata-rata bulanan × Qty.
Untuk Nama HPP = `HPP FED`, HPP lalu dikali atau dibagi pengali sesuai cara hitung per bulan (2026: Jan–Apr dikali, Mei–Okt dibagi, Nov–Des tanpa pengali). Diatur di menu Admin.

## Keamanan
- Token Accurate disimpan di **Supabase → Edge Functions → Secrets** (`ACCURATE_API_TOKEN`, `ACCURATE_SIGNATURE_SECRET`), tidak pernah di repo ini.
- Kunci Supabase di `index.html` adalah kunci *publishable* (aman di browser). Data tetap hanya bisa dibaca setelah login, sesuai role.

## Ganti tahun
Web yang sama dipakai terus. Di dashboard ada pilihan **Tahun**. Untuk tahun baru:
1. Admin → **Rumus & target** → pilih tahun baru → klik **Siapkan tahun** (menyalin dari tahun sebelumnya).
2. Ubah % target, cara hitung HPP FED, pengali, dan target per sales sesuai aturan tahun itu.
3. Upload HPP tahun itu di Admin → **Upload HPP**.
