-- Diterapkan 23 Des 2026. Pesanan tertahan batas piutang:
--   sales pembuat  : notifikasi HP, diulang tiap 5 menit sampai dibuka (hanya 07.00-19.00 WIB)
--   admin & finance: satu email per pesanan (alamat di secret HELD_TO)
alter table public.sales_orders
  add column if not exists held_at timestamptz,
  add column if not exists held_seen_at timestamptz,
  add column if not exists held_pushed_at timestamptz,
  add column if not exists held_mailed_at timestamptz,
  add column if not exists held_mail_tries int not null default 0;

-- Setiap kali pesanan jadi 'tertahan', hitungan notifikasi mulai dari awal.
-- Pesanan yang sudah tertahan sebelum fitur ini dipasang (held_at kosong) tidak dikirimi apa pun.
create or replace function private.sales_orders_held() returns trigger
language plpgsql set search_path = public as $$
begin
  if new.send_status = 'tertahan' and old.send_status is distinct from 'tertahan' then
    new.held_at := now(); new.held_seen_at := null; new.held_pushed_at := null;
    new.held_mailed_at := null; new.held_mail_tries := 0;
  end if;
  return new;
end $$;
drop trigger if exists sales_orders_held on public.sales_orders;
create trigger sales_orders_held before update of send_status on public.sales_orders
  for each row execute function private.sales_orders_held();

-- Sales membuka pesanannya -> bunyi ulang berhenti
create or replace function public.order_held_seen(p_id bigint) returns void
language sql security definer set search_path = public as $$
  update public.sales_orders set held_seen_at = now()
   where id = p_id and user_id = auth.uid() and held_at is not null and held_seen_at is null
$$;
revoke all on function public.order_held_seen(bigint) from public, anon;
grant execute on function public.order_held_seen(bigint) to authenticated;

-- Apa yang perlu dikirim sekarang (dipakai edge function held-notify)
create or replace function public.held_due() returns jsonb
language sql stable security definer set search_path = public as $$
  with h as (
    select * from public.sales_orders where send_status = 'tertahan' and status = 'baru' and held_at is not null
  ), p as (
    select h.id, h.cust_name, h.user_id from h
     where h.held_seen_at is null
       and (h.held_pushed_at is null or h.held_pushed_at < now() - interval '4 minutes 50 seconds')
       and (now() at time zone 'Asia/Jakarta')::time >= '07:00' and (now() at time zone 'Asia/Jakarta')::time < '19:00'
  )
  select jsonb_build_object(
    'push', coalesce((select jsonb_agg(jsonb_build_object('order_id', p.id, 'cust', p.cust_name,
        'subs', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth))
                            from public.push_subs s where s.user_id = p.user_id), '[]'::jsonb))) from p), '[]'::jsonb),
    'mail', coalesce((select jsonb_agg(jsonb_build_object('order_id', h.id, 'cust', h.cust_name,
        'sales', coalesce(h.user_name, h.salesman), 'total', h.total, 'reason', h.send_error))
        from h where h.held_mailed_at is null and h.held_mail_tries < 5), '[]'::jsonb))
$$;

create or replace function public.held_mark(p_pushed bigint[], p_mailed bigint[], p_mail_failed bigint[]) returns void
language sql security definer set search_path = public as $$
  update public.sales_orders set held_pushed_at = now() where id = any (p_pushed);
  update public.sales_orders set held_mailed_at = now() where id = any (p_mailed);
  update public.sales_orders set held_mail_tries = held_mail_tries + 1 where id = any (p_mail_failed);
$$;
revoke all on function public.held_due() from public, anon, authenticated;
revoke all on function public.held_mark(bigint[], bigint[], bigint[]) from public, anon, authenticated;
grant execute on function public.held_due() to service_role;
grant execute on function public.held_mark(bigint[], bigint[], bigint[]) to service_role;

create or replace function private.call_held(dry boolean default false) returns bigint
language sql security definer set search_path to 'public', 'private', 'extensions' as $$
  select net.http_post(
    url := 'https://dnvfrvucvaqigcrfxlti.supabase.co/functions/v1/held-notify',
    headers := jsonb_build_object('Content-Type','application/json','x-cron-key',(select value from private.config where key='cron_key')),
    body := jsonb_build_object('dry', dry), timeout_milliseconds := 60000);
$$;
revoke all on function private.call_held(boolean) from public, anon, authenticated;

-- tiap menit, tapi fungsi hanya dipanggil kalau ada pesanan tertahan yang perlu dikirimi
select cron.unschedule('held-notify') where exists (select 1 from cron.job where jobname = 'held-notify');
select cron.schedule('held-notify', '* * * * *', $$select private.call_held(false) where exists (
  select 1 from public.sales_orders o where o.send_status = 'tertahan' and o.status = 'baru' and o.held_at is not null
    and ((o.held_mailed_at is null and o.held_mail_tries < 5)
      or (o.held_seen_at is null and (o.held_pushed_at is null or o.held_pushed_at < now() - interval '4 minutes 50 seconds')
          and (now() at time zone 'Asia/Jakarta')::time >= '07:00' and (now() at time zone 'Asia/Jakarta')::time < '19:00')))$$);
