-- Pesanan Penjualan yang ada di Accurate (diinput admin langsung maupun dari web), hanya baca.
-- Diisi job accurate-sync 'orders' tiap 5 menit, jendela: sejak awal bulan lalu.
create table if not exists public.acc_orders (
  id bigint primary key,            -- id Pesanan Penjualan di Accurate
  number text not null,
  trans_date date,
  customer_id bigint,
  customer_no text,
  customer text,
  salesman text,                    -- salesman default pelanggan (aturan yang sama dengan dashboard)
  total numeric,                    -- totalAmount Accurate, termasuk PPN
  status text,
  status_name text,
  po_number text,
  description text,
  pct_shipped numeric,
  seen_round int not null default 0,
  synced_at timestamptz not null default now()
);
create index if not exists acc_orders_date on public.acc_orders (trans_date);
create index if not exists acc_orders_salesman on public.acc_orders (salesman);

-- salesman diambil dari data pelanggan tiap kali baris ditulis (tiap putaran sync)
create or replace function private.acc_orders_salesman() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.salesman := (select c.default_salesman from public.customers c where c.id = new.customer_id);
  return new;
end $$;
drop trigger if exists acc_orders_salesman on public.acc_orders;
create trigger acc_orders_salesman before insert or update on public.acc_orders
  for each row execute function private.acc_orders_salesman();

alter table public.acc_orders enable row level security;
drop policy if exists "baca pesanan accurate" on public.acc_orders;
create policy "baca pesanan accurate" on public.acc_orders for select to authenticated using (
  (select my_role()) in ('admin', 'manager')
  or salesman = any ((select my_salesmen())::text[]));
revoke all on public.acc_orders from anon, authenticated;
grant select on public.acc_orders to authenticated;

select cron.unschedule('sync-orders') where exists (select 1 from cron.job where jobname = 'sync-orders');
select cron.schedule('sync-orders', '3-59/5 * * * *', $$select private.call_sync('orders')$$);
