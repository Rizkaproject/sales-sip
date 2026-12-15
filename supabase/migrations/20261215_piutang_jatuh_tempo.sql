-- Ringkasan piutang jatuh tempo untuk menu Kunjungan (diminta 15 Des 2026).
-- Sumber: ar_open (faktur belum lunas, sync job "credit" tiap 10 menit). Tidak menyimpan data baru.
-- Kelompok umur lewat tempo: 1-30, 31-60, 61-90, 91-120, >120 hari; persen dari nilai rupiah.
-- 5 toko dengan faktur paling lama lewat tempo, beserta daftar fakturnya.
-- Toko dengan salesman "Blacklist" tidak dihitung (diputuskan admin 15 Des 2026).
-- Sales/supervisor hanya toko dari nama salesman di akunnya; admin/manager semua toko.
create or replace function public.ar_overdue()
returns jsonb language sql stable security definer set search_path to 'public' as $$
  with mine as (
    select a.customer_id, c.customer_no, c.name, c.default_salesman sales, a.number, a.due_date, a.owing,
           (current_date - a.due_date) od
    from public.ar_open a join public.customers c on c.id = a.customer_id
    where auth.uid() is not null and a.owing > 0
      and coalesce(c.default_salesman, '') <> 'Blacklist'
      and (my_role() in ('admin', 'manager') or c.default_salesman = any (my_salesmen()))),
  late as (
    select *, case when od <= 30 then 1 when od <= 60 then 2 when od <= 90 then 3 when od <= 120 then 4 else 5 end bk
    from mine where due_date < current_date),
  bk as (select bk, round(sum(owing)) amt, count(distinct customer_id) toko, count(*) inv from late group by bk),
  top as (
    select customer_id, customer_no, name, sales, max(od) days, round(sum(owing)) owing, count(*) inv
    from late group by customer_id, customer_no, name, sales order by max(od) desc, sum(owing) desc limit 5)
  select jsonb_build_object(
    'as_of', (select max(synced_at) from public.ar_open),
    'total', (select coalesce(round(sum(owing)), 0) from mine),
    'late', (select coalesce(round(sum(owing)), 0) from late),
    'inv', (select count(*) from late),
    'toko', (select count(distinct customer_id) from late),
    'buckets', (select coalesce(jsonb_agg(jsonb_build_object('k', b.k, 'amt', coalesce(bk.amt, 0), 'toko', coalesce(bk.toko, 0), 'inv', coalesce(bk.inv, 0)) order by b.k), '[]')
                from generate_series(1, 5) b(k) left join bk on bk.bk = b.k),
    'top', (select coalesce(jsonb_agg(jsonb_build_object('no', t.customer_no, 'name', t.name, 'sales', t.sales, 'days', t.days, 'owing', t.owing, 'inv', t.inv,
              'f', (select jsonb_agg(jsonb_build_array(l.number, l.due_date, l.od, round(l.owing)) order by l.due_date)
                    from late l where l.customer_id = t.customer_id)) order by t.days desc, t.owing desc), '[]') from top t))
$$;
revoke all on function public.ar_overdue() from public, anon;
grant execute on function public.ar_overdue() to authenticated;

-- Piutang satu toko (cek sebelum atau saat berkunjung): semua faktur belum lunas, yang sudah dan belum jatuh tempo.
-- Sales/supervisor hanya tokonya sendiri (sama seperti credit_info).
create or replace function public.ar_customer(p_customer_no text)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare c record;
begin
  if auth.uid() is null then raise exception 'Belum login'; end if;
  select id, customer_no, name, default_salesman into c from public.customers where customer_no = p_customer_no;
  if c.id is null then raise exception 'Toko tidak ditemukan'; end if;
  if coalesce(my_role(), '') not in ('admin', 'manager') and not coalesce(c.default_salesman = any (my_salesmen()), false) then
    raise exception 'Toko ini bukan toko dari akun Anda';
  end if;
  return (
    with f as (select number, trans_date, due_date, (current_date - due_date) od, owing
               from public.ar_open where customer_id = c.id and owing > 0)
    select jsonb_build_object(
      'no', c.customer_no, 'name', c.name, 'sales', c.default_salesman,
      'as_of', (select max(synced_at) from public.ar_open),
      'late', (select coalesce(round(sum(owing)), 0) from f where od > 0),
      'late_n', (select count(*) from f where od > 0),
      'max_days', (select max(od) from f where od > 0),
      'due', (select coalesce(round(sum(owing)), 0) from f where od <= 0),
      'due_n', (select count(*) from f where od <= 0),
      'f', (select coalesce(jsonb_agg(jsonb_build_array(number, trans_date, due_date, od, round(owing)) order by due_date), '[]') from f)));
end $$;
revoke all on function public.ar_customer(text) from public, anon;
grant execute on function public.ar_customer(text) to authenticated;
