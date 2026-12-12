-- Menu Pelanggan: filter kategori barang (kategori barang Accurate).
-- Tanpa kategori -> tetap dari sales_summary (seperti sebelumnya).
-- Dengan kategori -> dari item_summary (ringkasan per barang, sudah punya kolom cat). RLS sama.
drop function if exists public.toko_pivot(integer, integer[], text[], text[], text[]);
create or replace function public.toko_pivot(p_year integer, p_months integer[], p_salesman text[] default null,
  p_group text[] default null, p_city text[] default null, p_cat text[] default null)
returns jsonb language sql stable set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_array(customer, city, month, om, pr)), '[]') from (
    select customer, max(city) city, month, sum(om) om, sum(om - hpp) pr from public.sales_summary
    where (p_cat is null or cardinality(p_cat) = 0)
      and year = p_year and month = any(p_months) and customer is not null
      and (p_salesman is null or cardinality(p_salesman) = 0 or salesman = any(p_salesman))
      and (p_group is null or cardinality(p_group) = 0 or hpp_group = any(p_group))
      and (p_city is null or cardinality(p_city) = 0 or city = any(p_city))
    group by customer, month
    union all
    select customer, max(city) city, month, sum(om) om, sum(om - coalesce(hpp, 0)) pr from public.item_summary
    where p_cat is not null and cardinality(p_cat) > 0 and cat = any(p_cat)
      and year = p_year and month = any(p_months) and customer is not null
      and (p_salesman is null or cardinality(p_salesman) = 0 or salesman = any(p_salesman))
      and (p_group is null or cardinality(p_group) = 0 or hpp_group = any(p_group))
      and (p_city is null or cardinality(p_city) = 0 or city = any(p_city))
    group by customer, month) x $$;
revoke all on function public.toko_pivot(integer, integer[], text[], text[], text[], text[]) from public, anon;
grant execute on function public.toko_pivot(integer, integer[], text[], text[], text[], text[]) to authenticated;

-- Pilihan kategori untuk dropdown (yang ada penjualannya di tahun itu)
create or replace function public.toko_cats(p_year integer)
returns text[] language sql stable set search_path = public as $$
  select coalesce(array_agg(distinct cat order by cat), '{}') from public.item_summary where year = p_year and cat is not null $$;
revoke all on function public.toko_cats(integer) from public, anon;
grant execute on function public.toko_cats(integer) to authenticated;
