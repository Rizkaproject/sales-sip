# Dashboard Penjualan SIP — catatan untuk Claude

Web laporan penjualan untuk **CV Sukses Indo Pratama (SIP)**, distributor Federal Kabel. Pengganti laporan Looker Studio.
Pemilik/pengguna utama: Riska (admin). Balas dalam **Bahasa Indonesia**, santai, singkat, kata-kata sederhana, jelaskan "kenapa" secara singkat.

## Arsitektur
- **Frontend**: satu file `index.html` (vanilla JS, supabase-js UMD 2.49.4, SheetJS hanya untuk upload HPP). Di-host di GitHub Pages: https://rizkaproject.github.io/sales-sip/ (push ke `main` = langsung tayang).
- **Backend**: Supabase project `dnvfrvucvaqigcrfxlti` (Postgres + RLS + Edge Functions + pg_cron + pg_net).
- **Sumber data**: Accurate Online API (**hanya baca, jangan pernah mengubah data di Accurate**). Token ada di Edge Function Secrets `ACCURATE_API_TOKEN` dan `ACCURATE_SIGNATURE_SECRET` — jangan pernah minta token/password lewat chat.

## Edge Functions (`supabase/functions/`)
- `accurate-sync` — dipanggil pg_cron lewat `private.call_sync(job)` (header `x-cron-key`). Job: `list` (daftar faktur → `invoice_queue`), `detail` (rincian faktur → `sales_lines`, klaim aman via `claim_invoices`), `retur` (retur penjualan → baris minus `is_return`), `items`, `stock` (gudang HRC/KEN/SBY).
- `accurate-probe` — uji baca Accurate dari SQL: `private.probe(tag, calls jsonb)`, hasil di tabel `accurate_probe`. Hanya endpoint list/detail/get-*.
- `accurate-stock` — stok real-time per barang.
- `admin-users` — undang pengguna / kirim ulang link / ubah role / hapus. Link berformat `SITE?t=<hashed_token>&k=invite|recovery` (aman dari pratinjau WhatsApp; kode dipakai saat tombol ditekan).
- **Saat deploy, kirim isi file persis dari repo** (pernah boot error karena `accurate.ts` terkirim tanpa `isoDate`).

## Aturan data yang sudah disepakati
- **Salesman = salesman default di data pelanggan (saat ini)**, sama seperti laporan Accurate "Penjualan Pelanggan per Barang" dan Looker. Diatur `settings.salesman_basis` = `pelanggan` (bisa `faktur`), lewat fungsi `line_salesman()`. Tabel `customers` diperbarui tiap 3 jam. Untuk 2027 akan dibahas lagi dengan atasan.
- **Nama salesman langsung mengikuti Accurate** (sejak 8 Des 2026; `salesman_map` dikosongkan, cadangan di `private.salesman_map_backup`). Target diisi per nama Accurate. Akun sales/supervisor dicentang satu atau beberapa nama Accurate (`profiles.salesman` dipisah `;`).
- **Retur mengurangi omset** di bulan returnya (nilai `returnAmount`, sebelum pajak).
- Omset = `salesAmount` (sebelum pajak). Sudah dicek: Jan–Nov 2026 sama persis dengan laporan Accurate.
- Cabang dari akhiran nomor faktur (`/JKT`, `/SBY`).
- **Profit** = omset − HPP. HPP = biaya satuan bulan itu × qty; khusus Nama HPP "HPP FED" disesuaikan per bulan (`month_rules.fed_op`: kali Jan–Apr, bagi Mei–Okt, tidak Nov–Des; pengali di `fed_multiplier`).
- **HPP diupload tiap akhir bulan** dari laporan Accurate **"Nilai Persediaan"** (1 bulan): HPP satuan = nilai keluar ÷ qty keluar, Nama HPP dari kolom "Nama Beban Pokok Penjualan". Format Master HPP lama juga masih diterima. HPP dari API Accurate (get-nearest-cost) **tidak** cocok dengan pembukuan — jangan dipakai.
- Target bulanan = target tahunan × `month_rules.pct_target`. Porsi target per Nama HPP di `hpp_targets`.
- Dashboard membaca tabel ringkasan `sales_summary` (dibangun `refresh_summary()`, tiap 10 menit, atau ±1 menit setelah admin minta lewat `request_refresh`).

## Kunjungan & Pesanan (sejak 9 Des 2026, pengganti Salesmania)
- Menu **Kunjungan**: check-in/check-out (jam dari server, lokasi GPS hanya dicatat), jenis kunjungan (`visit_types`, diatur admin), catatan + pengingat kunjungan berikutnya, "Catat tanpa kunjungan" (order WA, `remote=true`), calon pelanggan (`prospects`) yang bisa dihubungkan ke pelanggan Accurate.
- Sales/supervisor hanya bisa memilih **toko dari nama salesman Accurate di akunnya** (dicek juga di fungsi database). Admin/manager semua toko.
- **Pesanan** (`sales_orders`, `sales_order_lines`): harga = `items.unit_price` (harga jual Accurate per unit 1, **sudah termasuk PPN**), dihitung di server; sales hanya isi qty, satuan, diskon %. Admin menandai "sudah diproses" + no. Pesanan Penjualan Accurate.
- **Pesanan di Accurate** (`acc_orders`, job `orders` tiap 5 menit, hanya baca, sejak awal bulan lalu): tab Pesanan punya filter Sumber (semua / dari sales / di Accurate). Salesman = salesman default pelanggan (trigger dari `customers`). "Total semua" = pesanan Accurate + pesanan web yang masih Baru (yang sudah diproses dianggap sudah ada di Accurate). Nomor berakhiran `/SM` = pesanan dari Salesmania (dikonfirmasi Riska 9 Des 2026), diberi tanda "Salesmania".
- Rencana berikutnya: kirim otomatis ke Accurate setelah Riska menyiapkan izin API tulis (scope sales_order save) — **jangan menulis ke Accurate sebelum itu disetujui**.
- Omset dashboard sebelum pajak; nilai pesanan termasuk PPN — jangan dibandingkan langsung.

## Hal yang masih terbuka
- Target margin 11,7% — belum dikonfirmasi Riska.
- NYYHY 1KV digabung ke NYYHY atau tidak — belum dijawab.
- Nama berkurung (mis. "Raufan (Eswin)", "Eswin (Zhengga)") tidak masuk target mana pun sampai admin menambah targetnya; Sales JKT 1/2 dan SBY 1 bukan nama Accurate — keputusan admin.
- Porsi target per Nama HPP belum dipakai di dashboard (ditawarkan, belum dijawab).
- Upload HPP Desember awal Januari 2027.
- Project Supabase masih di akun pribadi; rencana pindah ke akun perusahaan setelah disetujui Pak Ryan.

## Cara kerja
- Uji tampilan dengan Playwright memakai mock Supabase sebelum push.
- Commit ke `main` lalu push; GitHub Pages tayang 1–2 menit kemudian.
- Semua yang akan dikirim ke orang lain adalah draf; ingatkan untuk dicek dulu.
