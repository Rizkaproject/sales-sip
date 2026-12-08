-- Laporan perpindahan salesman per pelanggan (berdasarkan nama salesman di faktur)
-- dan perbandingan omset: dasar "data pelanggan" vs "faktur".
-- Hanya admin/manager. Nama salesman sudah dirapikan lewat salesman_map.

-- Perpindahan dihitung PER CABANG (akhiran no faktur /JKT, /SBY): faktur JKT hanya dibandingkan
-- dengan faktur JKT, dst. Pelanggan yang belanja di dua cabang dengan salesman berbeda tidak dianggap pindah.
-- Satu baris per perpindahan: [tanggal faktur pertama dengan salesman baru, pelanggan, kota,
-- no faktur, dari, ke, omset pelanggan sejak pindah s/d pindah berikutnya,
--  no faktur terakhir dengan salesman lama, tanggalnya, cabang]
create or replace function public.salesman_moves(p_year int)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $function$
begin
  if coalesce(my_role(), '') not in ('admin', 'manager') then raise exception 'Khusus admin'; end if;
  return coalesce((
    with inv as (
      select s.customer, max(s.city) city, s.invoice_no, min(s.trans_date) d,
             coalesce(nullif(split_part(s.invoice_no, '/', 3), ''), '-') cab,
             max(coalesce(m.nama, s.salesman)) sm, sum(coalesce(s.amount, 0)) om
      from public.sales_lines s left join public.salesman_map m on m.accurate_name = s.salesman
      where not coalesce(s.is_return, false) and s.salesman is not null
        and s.trans_date between make_date(p_year - 1, 1, 1) and make_date(p_year, 12, 31)
      group by s.customer, s.invoice_no),
    seq as (select *, lag(sm) over w prev, lag(invoice_no) over w prev_inv, lag(d) over w prev_d
            from inv window w as (partition by customer, cab order by d, invoice_no)),
    grp as (select *, count(*) filter (where prev is distinct from sm) over (partition by customer, cab order by d, invoice_no) g from seq),
    blk as (select customer, cab, g, min(d) d, max(city) city, (array_agg(invoice_no order by d, invoice_no))[1] inv,
                   (array_agg(prev order by d, invoice_no))[1] dari, max(sm) ke, sum(om) om,
                   (array_agg(prev_inv order by d, invoice_no))[1] prev_inv, (array_agg(prev_d order by d, invoice_no))[1] prev_d
            from grp group by customer, cab, g)
    select jsonb_agg(jsonb_build_array(d, customer, city, inv, dari, ke, om, prev_inv, prev_d, cab) order by d desc, customer)
    from blk where dari is not null and extract(year from d) = p_year
  ), '[]'::jsonb);
end $function$;

-- Omset per salesman tahun itu menurut dua dasar: [salesman, omset dasar pelanggan, omset dasar faktur]
create or replace function public.salesman_basis_compare(p_year int)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $function$
begin
  if coalesce(my_role(), '') not in ('admin', 'manager') then raise exception 'Khusus admin'; end if;
  return coalesce((
    with b as (
      select coalesce(mp.nama, coalesce(c.default_salesman, s.customer_salesman, s.salesman)) pel,
             coalesce(mf.nama, s.salesman) fak, coalesce(s.amount, 0) amt
      from public.sales_lines s
      left join public.customers c on c.id = s.customer_id
      left join public.salesman_map mp on mp.accurate_name = coalesce(c.default_salesman, s.customer_salesman, s.salesman)
      left join public.salesman_map mf on mf.accurate_name = s.salesman
      where s.trans_date between make_date(p_year, 1, 1) and make_date(p_year, 12, 31)),
    p as (select pel n, sum(amt) v from b group by 1),
    f as (select fak n, sum(amt) v from b group by 1)
    select jsonb_agg(jsonb_build_array(coalesce(p.n, f.n), coalesce(p.v, 0), coalesce(f.v, 0))
                     order by abs(coalesce(f.v, 0) - coalesce(p.v, 0)) desc)
    from p full join f on f.n = p.n
  ), '[]'::jsonb);
end $function$;

revoke all on function public.salesman_moves(int) from public, anon;
revoke all on function public.salesman_basis_compare(int) from public, anon;
grant execute on function public.salesman_moves(int) to authenticated;
grant execute on function public.salesman_basis_compare(int) to authenticated;
