-- Pesanan dari sales (saat kunjungan atau tanpa kunjungan, misalnya order lewat WA).
-- Harga diambil dari harga jual barang di Accurate (items.unit_price, sudah termasuk PPN), sales hanya mengisi qty dan diskon.
-- Tahap 1: admin memproses pesanan ke Accurate secara manual lalu menandainya.
-- Tahap 2 (nanti, setelah ada izin API tulis): pesanan dikirim otomatis sebagai Pesanan Penjualan di Accurate.

alter table public.items add column if not exists unit_price numeric;  -- harga jual per satuan dasar (unit 1)

-- Daftar barang untuk Cek stok & form pesanan: ditambah harga jual (posisi ke-10)
create or replace function public.stock_list()
returns jsonb language sql stable set search_path to 'public' as $function$
  select jsonb_build_object(
    'items', coalesce((select jsonb_agg(jsonb_build_array(i.no, i.name, i.category, i.quantity, i.available, i.unit,
                (select jsonb_object_agg(s.warehouse, s.qty) from public.item_stock s where s.item_no = i.no and s.qty <> 0),
                i.unit2, i.ratio2, i.unit_price) order by i.name)
              from public.items i
              where coalesce(i.item_type,'INVENTORY') = 'INVENTORY' and coalesce(i.suspended, false) = false), '[]'),
    'warehouses', coalesce((select jsonb_agg(w order by w) from (select distinct warehouse w from public.item_stock where qty <> 0) x), '[]'),
    'updated', (select max(stock_at) from public.items)
  ) $function$;

create table if not exists public.sales_orders (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  user_name text,
  salesman text not null,
  customer_no text,
  prospect_id bigint references public.prospects(id) on delete set null,
  cust_name text not null,
  visit_id bigint references public.visits(id) on delete set null,
  note text,
  total numeric not null default 0,           -- termasuk PPN (harga Accurate sudah termasuk PPN), setelah diskon
  status text not null default 'baru' check (status in ('baru', 'diproses', 'batal')),
  accurate_no text,                            -- nomor Pesanan Penjualan di Accurate (diisi admin / otomatis nanti)
  processed_at timestamptz,
  processed_by text,
  check (customer_no is not null or prospect_id is not null)
);
create table if not exists public.sales_order_lines (
  order_id bigint not null references public.sales_orders(id) on delete cascade,
  line_no int not null,
  item_no text not null,
  item_name text not null,
  qty numeric not null check (qty > 0),
  unit text not null,           -- satuan yang dipilih sales (unit 1 atau unit 2)
  ratio numeric not null default 1,  -- 1 unit yang dipilih = ratio × unit 1
  price numeric not null,       -- harga per satuan yang dipilih, dari Accurate
  disc_pct numeric not null default 0 check (disc_pct >= 0 and disc_pct <= 100),
  amount numeric not null,      -- qty × price × (1 − diskon)
  primary key (order_id, line_no)
);
create index if not exists sales_orders_created on public.sales_orders (created_at);
create index if not exists sales_orders_status on public.sales_orders (status, created_at);

alter table public.sales_orders enable row level security;
alter table public.sales_order_lines enable row level security;
drop policy if exists "baca pesanan" on public.sales_orders;
create policy "baca pesanan" on public.sales_orders for select to authenticated using (
  (select my_role()) in ('admin', 'manager') or user_id = (select auth.uid())
  or ((select my_role()) = 'supervisor' and salesman = any ((select my_salesmen())::text[])));
drop policy if exists "baca baris pesanan" on public.sales_order_lines;
create policy "baca baris pesanan" on public.sales_order_lines for select to authenticated using (
  exists (select 1 from public.sales_orders o where o.id = order_id));  -- ikut aturan baca pesanan
revoke insert, update, delete on public.sales_orders, public.sales_order_lines from anon, authenticated;
grant select on public.sales_orders, public.sales_order_lines to authenticated;

-- Simpan pesanan. p_lines = [{item_no, qty, unit2 (true kalau pakai satuan besar), disc}]
-- Harga dihitung di server dari data barang Accurate, bukan dari HP.
create or replace function public.order_save(p_lines jsonb, p_customer_no text default null, p_prospect_id bigint default null,
  p_visit_id bigint default null, p_note text default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare
  me public.profiles; mine text[]; v_sm text; v_name text; v_no text; v_pid bigint; v_id bigint;
  l jsonb; it public.items; n int := 0; v_qty numeric; v_disc numeric; v_ratio numeric; v_unit text; v_price numeric; v_total numeric := 0;
begin
  select * into me from public.profiles where id = auth.uid();
  if me.id is null then raise exception 'Belum login'; end if;
  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then raise exception 'Isi minimal satu barang'; end if;
  mine := my_salesmen();
  if p_visit_id is not null then
    select customer_no, prospect_id into p_customer_no, p_prospect_id from public.visits where id = p_visit_id and user_id = me.id;
    if not found then raise exception 'Kunjungan tidak ditemukan'; end if;
  end if;
  if p_customer_no is not null then
    select c.name, c.customer_no, c.default_salesman into v_name, v_no, v_sm from public.customers c where c.customer_no = p_customer_no;
    if v_no is null then raise exception 'Pelanggan tidak ditemukan'; end if;
    if coalesce(me.role, '') not in ('admin', 'manager') and not coalesce(v_sm = any (mine), false) then raise exception 'Toko ini bukan toko dari akun Anda'; end if;
  elsif p_prospect_id is not null then
    select p.name, p.salesman into v_name, v_sm from public.prospects p where p.id = p_prospect_id;
    if v_name is null then raise exception 'Calon pelanggan tidak ditemukan'; end if;
    if coalesce(me.role, '') not in ('admin', 'manager') and not (coalesce(v_sm = any (mine), false)
       or exists (select 1 from public.prospects where id = p_prospect_id and created_by = me.id)) then
      raise exception 'Calon pelanggan ini bukan dari akun Anda';
    end if;
    v_pid := p_prospect_id;
  else
    raise exception 'Pilih toko dulu';
  end if;
  if v_sm is null or not (v_sm = any (mine)) then v_sm := coalesce(mine[1], me.nama); end if;

  insert into public.sales_orders (user_id, user_name, salesman, customer_no, prospect_id, cust_name, visit_id, note)
  values (me.id, me.nama, v_sm, v_no, v_pid, v_name, p_visit_id, nullif(btrim(coalesce(p_note, '')), ''))
  returning id into v_id;

  for l in select * from jsonb_array_elements(p_lines) loop
    select * into it from public.items where no = l->>'item_no';
    if it.no is null then raise exception 'Barang % tidak ditemukan', l->>'item_no'; end if;
    if coalesce(it.unit_price, 0) <= 0 then raise exception 'Harga % belum ada di Accurate', it.name; end if;
    v_qty := (l->>'qty')::numeric;
    if v_qty is null or v_qty <= 0 then raise exception 'Qty % harus lebih dari 0', it.name; end if;
    v_disc := coalesce((l->>'disc')::numeric, 0);
    if v_disc < 0 or v_disc > 100 then raise exception 'Diskon % harus 0–100%%', it.name; end if;
    if coalesce((l->>'unit2')::boolean, false) and it.unit2 is not null and coalesce(it.ratio2, 0) > 0 then
      v_ratio := it.ratio2; v_unit := it.unit2;
    else
      v_ratio := 1; v_unit := coalesce(it.unit, '');
    end if;
    v_price := it.unit_price * v_ratio;
    n := n + 1;
    insert into public.sales_order_lines (order_id, line_no, item_no, item_name, qty, unit, ratio, price, disc_pct, amount)
    values (v_id, n, it.no, it.name, v_qty, v_unit, v_ratio, v_price, v_disc, round(v_qty * v_price * (1 - v_disc / 100), 2));
    v_total := v_total + round(v_qty * v_price * (1 - v_disc / 100), 2);
  end loop;
  update public.sales_orders set total = v_total where id = v_id;
  return jsonb_build_object('id', v_id, 'total', v_total);
end $function$;

-- Ubah status pesanan. Admin: diproses (isi nomor Accurate) / batal / kembali ke baru.
-- Sales: hanya membatalkan pesanannya sendiri yang masih "baru".
create or replace function public.order_set_status(p_id bigint, p_status text, p_accurate_no text default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare o public.sales_orders; r text := coalesce(my_role(), '');
begin
  select * into o from public.sales_orders where id = p_id;
  if o.id is null then raise exception 'Pesanan tidak ditemukan'; end if;
  if p_status not in ('baru', 'diproses', 'batal') then raise exception 'Status tidak dikenal'; end if;
  if r <> 'admin' and not (o.user_id = auth.uid() and o.status = 'baru' and p_status = 'batal') then
    raise exception 'Tidak punya akses';
  end if;
  update public.sales_orders set status = p_status,
         accurate_no = case when p_status = 'diproses' then nullif(btrim(coalesce(p_accurate_no, '')), '') else accurate_no end,
         processed_at = case when p_status = 'baru' then null else now() end,
         processed_by = case when p_status = 'baru' then null else (select nama from public.profiles where id = auth.uid()) end
   where id = p_id;
  insert into public.change_log (by_name, action)
  values ((select nama from public.profiles where id = auth.uid()), format('mengubah status pesanan #%s (%s) jadi %s', p_id, o.cust_name, p_status));
  return jsonb_build_object('ok', true);
end $function$;

revoke all on function public.order_save(jsonb, text, bigint, bigint, text) from public, anon;
revoke all on function public.order_set_status(bigint, text, text) from public, anon;
grant execute on function public.order_save(jsonb, text, bigint, bigint, text) to authenticated;
grant execute on function public.order_set_status(bigint, text, text) to authenticated;
