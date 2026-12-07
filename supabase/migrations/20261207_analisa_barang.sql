-- Menu "Analisa barang": ringkasan penjualan per barang.
-- Diisi oleh refresh_summary() (tiap 10 menit), dari satu kali baca v_sales.
create table if not exists public.item_summary (
  year int not null,
  month int not null,
  salesman text,
  customer text,
  city text,
  hpp_group text,
  cabang text,
  cat text not null,
  item text not null,
  qty numeric,
  om numeric,
  hpp numeric,
  no_hpp bigint not null default 0
);
create index if not exists item_summary_year_item_idx on public.item_summary (year, item);
create index if not exists item_summary_year_salesman_idx on public.item_summary (year, salesman);
alter table public.item_summary enable row level security;
drop policy if exists "baca ringkasan barang" on public.item_summary;
create policy "baca ringkasan barang" on public.item_summary for select to authenticated
  using (((select my_role()) = any (array['admin','manager'])) or (salesman = any ((select my_salesmen())::text[])));
revoke all on public.item_summary from anon;
grant select on public.item_summary to authenticated;

-- refresh_summary: v_sales dibaca sekali ke item_summary (rincian per barang),
-- lalu sales_summary diturunkan dari situ dengan rumus yang sama seperti sebelumnya
-- (om = sum(amount), hpp = sum(total_hpp), no_hpp = baris tanpa HPP, meter = qty kabel).
create or replace function public.refresh_summary() returns void
language plpgsql security definer set search_path to 'public' as $function$
begin
  create temp table _i on commit drop as
  select year, month, salesman, customer, city, hpp_group,
         nullif(split_part(invoice_no, '/', 3), '') cabang,
         coalesce(item_category, 'Tanpa kategori') cat, coalesce(item_name, item_no) item,
         sum(qty) qty, sum(amount) om, sum(total_hpp) hpp,
         count(*) filter (where unit_cost is null) no_hpp
  from public.v_sales
  group by 1, 2, 3, 4, 5, 6, 7, 8, 9;

  delete from public.item_summary;
  insert into public.item_summary (year, month, salesman, customer, city, hpp_group, cabang, cat, item, qty, om, hpp, no_hpp)
  select year, month, salesman, customer, city, hpp_group, cabang, cat, item, qty, om, hpp, no_hpp from _i;

  create temp table _s on commit drop as
  select year, month, salesman, customer, city, hpp_group,
         sum(om) om, sum(hpp) hpp, sum(no_hpp) no_hpp, cabang,
         case cat when 'FEDERAL NYM' then 'NYM' when 'FEDERAL NYMHY' then 'NYMHY'
           when 'FEDERAL NYYHY' then 'NYYHY' when 'FEDERAL SCREEN' then 'SCREEN' end kabel,
         sum(qty) meter
  from _i
  group by year, month, salesman, customer, city, hpp_group, 10, 11;
  delete from public.sales_summary;
  insert into public.sales_summary (year, month, salesman, customer, city, hpp_group, om, hpp, no_hpp, cabang, kabel, meter)
  select year, month, salesman, customer, city, hpp_group, om, hpp, no_hpp, cabang, kabel,
         case when kabel is null then 0 else coalesce(meter,0) end
  from _s;
end $function$;

-- Filter cabang (p_cabang): 'JKT', 'SBY', atau 'LAIN' (akhiran faktur lain / kosong).
-- Ranking + tren: satu baris per barang = [kategori, barang, [[bulan, qty, omset, profit], ...]].
-- SECURITY INVOKER (bawaan): RLS item_summary tetap berlaku untuk sales/supervisor.
create or replace function public.barang_pivot(p_year int, p_months int[], p_salesman text[] default null,
  p_group text[] default null, p_city text[] default null, p_cabang text[] default null)
returns jsonb language sql stable set search_path to 'public' as $function$
  select coalesce(jsonb_agg(jsonb_build_array(cat, item, ms)), '[]')
  from (
    select cat, item, jsonb_agg(jsonb_build_array(month, qty, round(om), round(om - hpp)) order by month) ms
    from (
      select cat, item, month, coalesce(sum(qty),0) qty, coalesce(sum(om),0) om, coalesce(sum(hpp),0) hpp
      from public.item_summary
      where year = p_year and month = any(p_months)
        and (p_salesman is null or cardinality(p_salesman) = 0 or salesman = any(p_salesman))
        and (p_group is null or cardinality(p_group) = 0 or hpp_group = any(p_group))
        and (p_city is null or cardinality(p_city) = 0 or city = any(p_city))
        and (p_cabang is null or cardinality(p_cabang) = 0 or cabang = any(p_cabang)
             or ('LAIN' = any(p_cabang) and (cabang is null or cabang not in ('JKT', 'SBY'))))
      group by cat, item, month
    ) x
    group by cat, item
  ) y
$function$;

-- Pembeli satu barang: [pelanggan, kota, salesman, bulan, qty, omset].
create or replace function public.barang_pembeli(p_year int, p_months int[], p_item text, p_salesman text[] default null,
  p_group text[] default null, p_city text[] default null, p_cabang text[] default null)
returns jsonb language sql stable set search_path to 'public' as $function$
  select coalesce(jsonb_agg(jsonb_build_array(customer, city, salesman, month, qty, round(om))), '[]')
  from (
    select coalesce(customer, '(tanpa nama)') customer, max(city) city, max(salesman) salesman, month,
           coalesce(sum(qty),0) qty, coalesce(sum(om),0) om
    from public.item_summary
    where year = p_year and month = any(p_months) and item = p_item
      and (p_salesman is null or cardinality(p_salesman) = 0 or salesman = any(p_salesman))
      and (p_group is null or cardinality(p_group) = 0 or hpp_group = any(p_group))
      and (p_city is null or cardinality(p_city) = 0 or city = any(p_city))
        and (p_cabang is null or cardinality(p_cabang) = 0 or cabang = any(p_cabang)
             or ('LAIN' = any(p_cabang) and (cabang is null or cabang not in ('JKT', 'SBY'))))
    group by 1, month
  ) x
$function$;

revoke execute on function public.barang_pivot(int, int[], text[], text[], text[], text[]) from public, anon;
revoke execute on function public.barang_pembeli(int, int[], text, text[], text[], text[], text[]) from public, anon;
grant execute on function public.barang_pivot(int, int[], text[], text[], text[], text[]) to authenticated;
grant execute on function public.barang_pembeli(int, int[], text, text[], text[], text[], text[]) to authenticated;
