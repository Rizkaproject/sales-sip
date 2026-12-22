-- Perbaikan batas 2 foto per calon pelanggan (22 Des 2026).
-- Sebelumnya subquery membandingkan folder dengan dirinya sendiri (selalu benar),
-- jadi yang dihitung SEMUA foto di bucket: setelah 2 foto di seluruh sistem, tidak ada yang bisa unggah lagi.
-- Sekarang dihitung per folder calon pelanggan yang sedang diunggah.
drop policy if exists "foto calon unggah" on storage.objects;
create policy "foto calon unggah" on storage.objects for insert to authenticated
with check (bucket_id = 'prospect-photos' and case
  when (storage.foldername(name))[1] ~ '^[0-9]{1,15}$' then
    prospect_photo_ok(((storage.foldername(name))[1])::bigint)
    and (select count(*) from storage.objects o where o.bucket_id = 'prospect-photos'
           and (storage.foldername(o.name))[1] = (storage.foldername(objects.name))[1]) < 2
  else false end);
