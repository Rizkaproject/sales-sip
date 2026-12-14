-- Ringkasan harian masukan lewat email (edge function feedback-digest), tiap pagi 07.00 WIB (00.00 UTC).
-- Hanya mengirim kalau ada masukan baru 24 jam terakhir. Kunci Resend & alamat tujuan ada di Edge Function Secrets.
create or replace function private.call_digest(dry boolean default false) returns bigint
language sql security definer set search_path to 'public', 'private', 'extensions' as $$
  select net.http_post(
    url := 'https://dnvfrvucvaqigcrfxlti.supabase.co/functions/v1/feedback-digest',
    headers := jsonb_build_object('Content-Type','application/json','x-cron-key',(select value from private.config where key='cron_key')),
    body := jsonb_build_object('dry', dry), timeout_milliseconds := 60000);
$$;
revoke all on function private.call_digest(boolean) from public, anon, authenticated;

select cron.unschedule('feedback-digest') where exists (select 1 from cron.job where jobname = 'feedback-digest');
select cron.schedule('feedback-digest', '0 0 * * *', $$select private.call_digest(false)$$);
