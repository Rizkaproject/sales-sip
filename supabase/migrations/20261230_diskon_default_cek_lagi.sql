-- Diterapkan 30 Des 2026. Masukan No 8 (diskon default barang) dan No 9 (cek lagi pesanan tertahan).

-- No 8: diskon default dari data barang Accurate, diisi job sync "stock"
alter table public.items add column if not exists default_disc text;

-- stock_list: tambah default_disc sebagai kolom ke-11
create or replace function public.stock_list() returns jsonb
language sql stable set search_path = public as $$
  select jsonb_build_object(
    'items', coalesce((select jsonb_agg(jsonb_build_array(i.no, i.name, i.category, i.quantity, i.available, i.unit,
                (select jsonb_object_agg(s.warehouse, s.qty) from public.item_stock s where s.item_no = i.no and s.qty <> 0),
                i.unit2, i.ratio2, i.unit_price, i.default_disc) order by i.name)
              from public.items i
              where coalesce(i.item_type,'INVENTORY') = 'INVENTORY' and coalesce(i.suspended, false) = false), '[]'),
    'warehouses', coalesce((select jsonb_agg(w order by w) from (select distinct warehouse w from public.item_stock where qty <> 0) x), '[]'),
    'updated', (select max(stock_at) from public.items)
  ) $$;

-- No 9: cek ulang batas piutang pesanan yang tertahan; kalau sudah lolos, masuk antrian kirim
create or replace function public.order_recheck(p_id bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare o public.sales_orders; r jsonb; v_auto boolean;
begin
  select * into o from public.sales_orders where id = p_id for update;
  if o.id is null then raise exception 'Pesanan tidak ditemukan'; end if;
  if coalesce(my_role(), '') <> 'admin' and o.user_id is distinct from auth.uid() then raise exception 'Ini bukan pesanan Anda'; end if;
  if o.status <> 'baru' or o.send_status is distinct from 'tertahan' then raise exception 'Pesanan ini tidak sedang tertahan'; end if;
  r := private.credit_eval(o.customer_no, o.total, o.id);
  if not coalesce((r->>'checked')::boolean, false) then
    raise exception 'Batas piutang belum bisa dicek: %', coalesce(r->>'note', 'data belum ada');
  end if;
  if jsonb_array_length(r->'reasons') > 0 then
    update public.sales_orders set send_error = (select string_agg(x, '; ') from jsonb_array_elements_text(r->'reasons') x) where id = o.id;
    return jsonb_build_object('ok', false, 'synced_at', r->'synced_at');
  end if;
  v_auto := coalesce((select value = 'true'::jsonb from public.settings where key = 'order_auto_send'), false);
  update public.sales_orders set send_status = case when v_auto then 'antri' end, send_error = null where id = o.id;
  insert into public.change_log (by_name, action)
  values ((select nama from public.profiles where id = auth.uid()), format('cek lagi pesanan #%s (%s): sudah lolos batas piutang', o.id, o.cust_name));
  return jsonb_build_object('ok', true, 'auto', v_auto);
end $$;
revoke all on function public.order_recheck(bigint) from public, anon;
grant execute on function public.order_recheck(bigint) to authenticated;
