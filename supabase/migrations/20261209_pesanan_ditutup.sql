-- Pesanan web yang ditutup di Accurate (status CLOSED) ikut berstatus "ditutup" di web, otomatis.
-- Dihubungkan lewat accurate_id (pesanan terkirim otomatis) atau nomor Accurate yang diisi admin.
-- Kalau dibuka lagi di Accurate, status web kembali "diproses". Sumber: acc_orders (sync tiap 5 menit).
alter table public.sales_orders drop constraint if exists sales_orders_status_check;
alter table public.sales_orders add constraint sales_orders_status_check check (status in ('baru', 'diproses', 'batal', 'ditutup'));
create index if not exists sales_orders_acc_id on public.sales_orders (accurate_id) where accurate_id is not null;
create index if not exists sales_orders_acc_no on public.sales_orders (accurate_no) where accurate_no is not null;

create or replace function private.acc_orders_to_web() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_st text := case when new.status = 'CLOSED' then 'ditutup' else 'diproses' end;
begin
  update public.sales_orders o
     set status = v_st, accurate_id = new.id,
         processed_at = case when o.status <> v_st then now() else o.processed_at end,
         processed_by = case when o.status <> v_st then 'Accurate' else o.processed_by end
   where (o.accurate_id = new.id or (o.accurate_id is null and o.accurate_no = new.number))
     and o.status in ('diproses', 'ditutup')
     and (o.status <> v_st or o.accurate_id is distinct from new.id);
  return null;
end $$;
drop trigger if exists acc_orders_to_web on public.acc_orders;
create trigger acc_orders_to_web after insert or update of status, number on public.acc_orders
  for each row execute function private.acc_orders_to_web();

-- sekali jalan untuk data yang sudah ada
update public.acc_orders set status = status where exists (
  select 1 from public.sales_orders o where o.accurate_id = acc_orders.id or (o.accurate_id is null and o.accurate_no = acc_orders.number));
