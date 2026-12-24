-- Faktur & retur yang diubah di Accurate dikenali dari lastUpdate (list.do tidak mengirim optLock).
alter table public.invoice_queue add column if not exists last_update text;
alter table public.return_sync add column if not exists last_update text;

-- faktur baru didahulukan, lalu yang diubah dari tanggal terbaru
create or replace function public.claim_invoices(n integer) returns setof bigint
language sql security definer set search_path to 'public' as $$
  update public.invoice_queue q set claimed_at = now()
  where q.id in (select id from public.invoice_queue
                 where status = 'pending' and (claimed_at is null or claimed_at < now() - interval '3 minutes')
                 order by (done_at is null) desc, trans_date desc limit n for update skip locked)
  returning q.id
$$;
