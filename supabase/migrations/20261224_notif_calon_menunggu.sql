-- Diterapkan 24 Des 2026. Pesanan calon toko yang menunggu dibuat di Accurate:
-- satu email per pesanan ke secret HELD_TO (kosong = DIGEST_TO). Dikirim lewat edge function held-notify.
alter table public.sales_orders
  add column if not exists wait_at timestamptz,
  add column if not exists wait_mailed_at timestamptz,
  add column if not exists wait_mail_tries int not null default 0;

-- Nama trigger sengaja "wait": jalan sesudah sales_orders_queue (urut abjad) yang mengisi send_status.
-- Pesanan yang sudah menunggu sebelum fitur ini dipasang (wait_at kosong) tidak dikirimi.
create or replace function private.sales_orders_wait() returns trigger
language plpgsql set search_path = public as $$
begin
  if new.send_status = 'tunggu_toko' and (tg_op = 'INSERT' or old.send_status is distinct from 'tunggu_toko') then
    new.wait_at := now(); new.wait_mailed_at := null; new.wait_mail_tries := 0;
  end if;
  return new;
end $$;
drop trigger if exists sales_orders_wait on public.sales_orders;
create trigger sales_orders_wait before insert or update of send_status on public.sales_orders
  for each row execute function private.sales_orders_wait();

create or replace function public.wait_due() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('order_id', o.id, 'cust', o.cust_name, 'address', p.address,
      'sales', coalesce(o.user_name, o.salesman), 'salesman', o.salesman, 'total', o.total) order by o.id), '[]'::jsonb)
    from public.sales_orders o join public.prospects p on p.id = o.prospect_id
   where o.send_status = 'tunggu_toko' and o.status = 'baru' and o.wait_at is not null
     and o.wait_mailed_at is null and o.wait_mail_tries < 5 and p.customer_no is null
$$;

create or replace function public.wait_mark(p_mailed bigint[], p_failed bigint[]) returns void
language sql security definer set search_path = public as $$
  update public.sales_orders set wait_mailed_at = now() where id = any (p_mailed);
  update public.sales_orders set wait_mail_tries = wait_mail_tries + 1 where id = any (p_failed);
$$;
revoke all on function public.wait_due() from public, anon, authenticated;
revoke all on function public.wait_mark(bigint[], bigint[]) from public, anon, authenticated;
grant execute on function public.wait_due() to service_role;
grant execute on function public.wait_mark(bigint[], bigint[]) to service_role;

-- jadwal held-notify diperluas: fungsi juga dipanggil kalau ada pesanan calon toko yang belum diemail
select cron.unschedule('held-notify') where exists (select 1 from cron.job where jobname = 'held-notify');
select cron.schedule('held-notify', '* * * * *', $$select private.call_held(false) where exists (
  select 1 from public.sales_orders o where o.status = 'baru' and (
    (o.send_status = 'tertahan' and o.held_at is not null
      and ((o.held_mailed_at is null and o.held_mail_tries < 5)
        or (o.held_seen_at is null and (o.held_pushed_at is null or o.held_pushed_at < now() - interval '4 minutes 50 seconds')
            and (now() at time zone 'Asia/Jakarta')::time >= '07:00' and (now() at time zone 'Asia/Jakarta')::time < '19:00')))
    or (o.send_status = 'tunggu_toko' and o.wait_at is not null and o.wait_mailed_at is null and o.wait_mail_tries < 5
        and exists (select 1 from public.prospects p where p.id = o.prospect_id and p.customer_no is null))))$$);
