-- Diskon bertingkat di pesanan, mis. "10+5+1" (masukan No 2, 22 Des 2026).
-- disc_text = tulisan yang diketik sales; disc_pct = diskon efektif (satu angka) yang dipakai hitung total dan dikirim ke Accurate.
-- Diskon efektif = 100 x (1 - (1-10%) x (1-5%) x (1-1%)). Server menghitung ulang dari disc_text, tidak percaya angka dari HP.
alter table public.sales_order_lines add column if not exists disc_text text;

create or replace function public.order_save(p_lines jsonb, p_customer_no text default null, p_prospect_id bigint default null, p_visit_id bigint default null, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $f$
declare
  me public.profiles; mine text[]; v_sm text; v_name text; v_no text; v_pid bigint; v_id bigint;
  l jsonb; it public.items; n int := 0; v_qty numeric; v_disc numeric; v_ratio numeric; v_unit text; v_price numeric; v_total numeric := 0;
  v_dtxt text; v_parts text[]; v_t text; v_keep numeric;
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
    v_dtxt := nullif(regexp_replace(coalesce(l->>'disc_text', ''), '\s', '', 'g'), '');
    if v_dtxt is not null then
      v_parts := string_to_array(v_dtxt, '+');
      if array_length(v_parts, 1) > 5 then raise exception 'Diskon % maksimal 5 tingkat', it.name; end if;
      v_keep := 1;
      foreach v_t in array v_parts loop
        if v_t !~ '^[0-9]+(\.[0-9]+)?$' or v_t::numeric > 100 then raise exception 'Diskon % tidak valid (contoh: 10+5+1)', it.name; end if;
        v_keep := v_keep * (1 - v_t::numeric / 100);
      end loop;
      v_disc := round(100 * (1 - v_keep), 6);
    end if;
    if v_disc < 0 or v_disc > 100 then raise exception 'Diskon % harus 0–100%%', it.name; end if;
    if coalesce((l->>'unit2')::boolean, false) and it.unit2 is not null and coalesce(it.ratio2, 0) > 0 then
      v_ratio := it.ratio2; v_unit := it.unit2;
    else
      v_ratio := 1; v_unit := coalesce(it.unit, '');
    end if;
    v_price := it.unit_price * v_ratio;
    n := n + 1;
    insert into public.sales_order_lines (order_id, line_no, item_no, item_name, qty, unit, ratio, price, disc_pct, disc_text, amount)
    values (v_id, n, it.no, it.name, v_qty, v_unit, v_ratio, v_price, v_disc, v_dtxt, round(v_qty * v_price * (1 - v_disc / 100), 2));
    v_total := v_total + round(v_qty * v_price * (1 - v_disc / 100), 2);
  end loop;
  update public.sales_orders set total = v_total where id = v_id;
  return jsonb_build_object('id', v_id, 'total', v_total);
end $f$;
