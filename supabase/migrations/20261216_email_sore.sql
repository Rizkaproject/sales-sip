-- DRAF (16 Des 2026) — belum dijalankan.
-- Email ringkasan pencapaian tiap hari 17.00 WIB (cadangan kalau notifikasi HP tidak bisa).
-- Isi dihitung dari fungsi yang sama dengan halaman Pencapaian (private.achv_rows + achievement_pace).

-- 1) Data laporan untuk edge function daily-email (hanya service role)
create or replace function public.report_data() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  y int := extract(year from now() at time zone 'Asia/Jakarta');
  m int := extract(month from now() at time zone 'Asia/Jakarta');
begin
  return jsonb_build_object('year', y, 'month', m,
    'rows', private.achv_rows(y, m, null),
    'pace', public.achievement_pace(y, m));
end $$;
revoke all on function public.report_data() from public, anon, authenticated;
grant execute on function public.report_data() to service_role;

-- 2) Jadwal: tiap hari 10.00 UTC = 17.00 WIB (x-cron-key seperti fungsi lain)
create or replace function private.call_email(dry boolean default false) returns bigint
language sql security definer set search_path to 'public', 'private', 'extensions' as $$
  select net.http_post(
    url := 'https://dnvfrvucvaqigcrfxlti.supabase.co/functions/v1/daily-email',
    headers := jsonb_build_object('Content-Type','application/json','x-cron-key',(select value from private.config where key='cron_key')),
    body := jsonb_build_object('dry', dry), timeout_milliseconds := 60000);
$$;
revoke all on function private.call_email(boolean) from public, anon, authenticated;

select cron.unschedule('daily-email') where exists (select 1 from cron.job where jobname = 'daily-email');
select cron.schedule('daily-email', '0 10 * * *', $$select private.call_email(false)$$);
