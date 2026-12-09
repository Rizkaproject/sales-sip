-- Batas piutang pelanggan (pengaturan Accurate "Pembatasan Piutang Pelanggan", per pelanggan).
-- Pesanan web yang melanggar batas: tetap tersimpan, send_status 'tertahan', TIDAK dikirim ke Accurate
-- sampai admin memutuskan ("Kirim tetap" atau batalkan).
-- Data diisi job accurate-sync 'credit' (tiap 10 menit, bertahap):
--   customer_limits : batas per pelanggan (customer/list.do)
--   ar_open         : faktur penjualan yang belum lunas (sales-invoice/list.do filter.outstanding)
create table if not exists public.customer_limits (
  customer_id bigint primary key,
  customer_no text,
  age_on boolean not null default false,      -- "Jika ada faktur dengan umur lebih dari N hari"
  age_days int,
  amt_on boolean not null default false,      -- "Jika total piutang & pesanan melebihi Rp"
  amt numeric,
  group_limit boolean not null default false, -- "Tergabung ke Pelanggan Induk" (belum diperiksa web)
  balance numeric,                            -- saldo piutang menurut Accurate
  seen_round int not null default 0,
  synced_at timestamptz not null default now()
);
create index if not exists customer_limits_no on public.customer_limits (customer_no);
create table if not exists public.ar_open (
  id bigint primary key,                      -- id faktur Accurate
  customer_id bigint,
  number text,
  trans_date date,
  due_date date,
  owing numeric,
  seen_round int not null default 0,
  synced_at timestamptz not null default now()
);
create index if not exists ar_open_cust on public.ar_open (customer_id);
alter table public.customer_limits enable row level security;
alter table public.ar_open enable row level security;
revoke all on public.customer_limits, public.ar_open from anon, authenticated;
-- dibaca lewat fungsi credit_info saja

alter table public.sales_orders drop constraint if exists sales_orders_send_status_check;
alter table public.sales_orders add constraint sales_orders_send_status_check
  check (send_status in ('antri', 'mengirim', 'terkirim', 'gagal', 'cek', 'tunggu_toko', 'tertahan'));

create or replace function private.rp(n numeric) returns text language sql immutable as
$$ select replace(to_char(round(coalesce(n, 0)), 'FM999,999,999,999,990'), ',', '.') $$;

-- Hitung batas untuk satu pelanggan. p_new = nilai pesanan baru, p_skip = id pesanan web yang sedang dihitung.
create or replace function private.credit_eval(p_customer_no text, p_new numeric default 0, p_skip bigint default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  c public.customers; l public.customer_limits; v_today date := (now() at time zone 'Asia/Jakarta')::date;
  v_owing numeric := 0; v_acc numeric := 0; v_web numeric := 0; v_old public.ar_open; v_reasons text[] := '{}';
begin
  select * into c from public.customers where customer_no = p_customer_no;
  if c.id is null then return jsonb_build_object('checked', false, 'note', 'Pelanggan tidak ditemukan'); end if;
  select * into l from public.customer_limits where customer_id = c.id;
  if l.customer_id is null then return jsonb_build_object('checked', false, 'note', 'Data batas piutang belum tersinkron'); end if;
  select coalesce(sum(owing), 0) into v_owing from public.ar_open where customer_id = c.id and owing > 0;
  -- pesanan di Accurate yang belum selesai (Menunggu / Sebagian diproses)
  select coalesce(sum(total), 0) into v_acc from public.acc_orders where customer_id = c.id and status in ('QUEUE', 'WAITING');
  -- pesanan web yang belum masuk Accurate
  select coalesce(sum(total), 0) into v_web from public.sales_orders
   where customer_no = p_customer_no and status = 'baru' and coalesce(send_status, '') not in ('terkirim')
     and (p_skip is null or id <> p_skip);
  if l.age_on and l.age_days is not null then
    select * into v_old from public.ar_open where customer_id = c.id and owing > 0 and trans_date < v_today - l.age_days
     order by trans_date limit 1;
    if v_old.id is not null then
      v_reasons := v_reasons || format('Ada faktur belum lunas lebih dari %s hari (%s, %s, sisa Rp %s)',
        l.age_days, v_old.number, to_char(v_old.trans_date, 'DD/MM/YYYY'), private.rp(round(v_old.owing)));
    end if;
  end if;
  if l.amt_on and l.amt is not null and v_owing + v_acc + v_web + coalesce(p_new, 0) > l.amt then
    v_reasons := v_reasons || format('Piutang + pesanan Rp %s melebihi batas Rp %s',
      private.rp(round(v_owing + v_acc + v_web + coalesce(p_new, 0))), private.rp(round(l.amt)));
  end if;
  return jsonb_build_object('checked', true, 'reasons', to_jsonb(v_reasons),
    'age_on', l.age_on, 'age_days', l.age_days, 'amt_on', l.amt_on, 'amt', l.amt,
    'owing', v_owing, 'open_acc', v_acc, 'open_web', v_web,
    'room', case when l.amt_on and l.amt is not null then l.amt - v_owing - v_acc - v_web end,
    'group_limit', l.group_limit, 'synced_at', l.synced_at);
end $$;

-- Untuk form pesanan: info batas toko (sales hanya toko miliknya)
create or replace function public.credit_info(p_customer_no text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_sm text;
begin
  if auth.uid() is null then raise exception 'Belum login'; end if;
  select default_salesman into v_sm from public.customers where customer_no = p_customer_no;
  if coalesce(my_role(), '') not in ('admin', 'manager') and not coalesce(v_sm = any (my_salesmen()), false) then
    raise exception 'Toko ini bukan toko dari akun Anda';
  end if;
  return private.credit_eval(p_customer_no, 0, null);
end $$;
revoke all on function public.credit_info(text) from public, anon;
grant execute on function public.credit_info(text) to authenticated;

-- Setelah pesanan tersimpan (baris barang sudah masuk & total sudah dihitung): periksa batas
create or replace function private.sales_orders_credit() returns trigger
language plpgsql security definer set search_path = public as $$
declare r jsonb;
begin
  if new.customer_no is null or new.status <> 'baru' or coalesce(new.send_status, '') in ('mengirim', 'terkirim', 'tertahan') then return null; end if;
  r := private.credit_eval(new.customer_no, new.total, new.id);
  if coalesce(jsonb_array_length(r->'reasons'), 0) > 0 then
    update public.sales_orders set send_status = 'tertahan',
      send_error = (select string_agg(x, '; ') from jsonb_array_elements_text(r->'reasons') x)
     where id = new.id;
  end if;
  return null;
end $$;
-- order_save mengisi total lewat UPDATE setelah semua baris masuk -> periksa di situ.
-- Juga saat calon pelanggan sudah jadi pelanggan Accurate (tunggu_toko -> antri).
drop trigger if exists sales_orders_credit on public.sales_orders;
create trigger sales_orders_credit after update of total, send_status on public.sales_orders
  for each row when (old.total is distinct from new.total or (old.send_status = 'tunggu_toko' and new.send_status = 'antri'))
  execute function private.sales_orders_credit();

-- jadwal sync batas & faktur belum lunas
select cron.unschedule('sync-credit') where exists (select 1 from cron.job where jobname = 'sync-credit');
select cron.schedule('sync-credit', '7-59/10 * * * *', $$select private.call_sync('credit')$$);
