-- Catatan jalannya jadwal (cron.job_run_details) bertambah ±1 MB/hari dan tidak pernah dihapus.
-- Setiap malam hapus yang lebih dari 7 hari. Hanya log "jadwal sudah jalan", bukan data penjualan.
select cron.unschedule('cleanup-cron-log') where exists (select 1 from cron.job where jobname = 'cleanup-cron-log');
select cron.schedule('cleanup-cron-log', '19 3 * * *',
  $$delete from cron.job_run_details where start_time < now() - interval '7 days'$$);
-- bersihkan sekali sekarang
delete from cron.job_run_details where start_time < now() - interval '7 days';
