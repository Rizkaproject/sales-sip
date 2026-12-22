-- Filter berantai: pilihan "Nama HPP" dan "Kota" hanya menampilkan yang benar-benar ada penjualannya
-- sesuai filter lain yang sedang dipilih (salesman, bulan, dan kota/Nama HPP).
-- Pilihan yang SEDANG dipilih tetap ikut tampil, supaya tidak hilang diam-diam.
-- Isi angka dashboard tidak berubah; hanya daftar pilihannya (group_opts, city_opts).
create or replace function public.dash(p_year integer, p_months integer[], p_salesman text[] default null, p_group text[] default null, p_city text[] default null)
 returns jsonb
 language sql
 stable
 set search_path to 'public'
as $function$
with yr as (select * from public.sales_summary where year = p_year),
base as (
  select * from yr
  where (p_salesman is null or cardinality(p_salesman)=0 or salesman = any(p_salesman))
    and (p_group is null or cardinality(p_group)=0 or hpp_group = any(p_group))
    and (p_city is null or cardinality(p_city)=0 or city = any(p_city))
),
f as (select * from base where month = any(p_months)),
sc as (select distinct salesman from base where salesman is not null
       union select salesman from public.targets where year = p_year and (p_salesman is null or cardinality(p_salesman)=0 or salesman = any(p_salesman))),
tg as (
  select t.salesman, r.month, t.target * r.pct_target / 100 as tgt
  from public.targets t join public.month_rules r on r.year = t.year
  where t.year = p_year and t.salesman in (select salesman from sc)
),
bm as (select month m, sum(om) om, sum(om-hpp) pr from base group by 1),
tm as (select month m, sum(tgt) t from tg group by 1),
fs as (select salesman s, sum(om) om, sum(om-hpp) pr from f group by 1),
ts as (select salesman s, sum(tgt) t from tg where month = any(p_months) group by 1),
mx as (select salesman s, month m, sum(om) om, sum(om-hpp) pr from base where salesman is not null group by 1,2)
select jsonb_build_object(
  'om', coalesce((select sum(om) from f),0),
  'pr', coalesce((select sum(om-hpp) from f),0),
  'no_hpp', coalesce((select sum(no_hpp) from f),0),
  'target', coalesce((select sum(tgt) from tg where month = any(p_months)),0),
  'by_month', (select jsonb_agg(jsonb_build_object('m',g,'om',coalesce(bm.om,0),'pr',coalesce(bm.pr,0),'t',coalesce(tm.t,0)) order by g)
               from generate_series(1,12) g left join bm on bm.m=g left join tm on tm.m=g),
  'by_group', coalesce((select jsonb_agg(x order by x.om desc) from (select hpp_group g, sum(om) om, sum(om-hpp) pr from f group by 1) x),'[]'),
  'by_toko', coalesce((select jsonb_agg(x order by x.om desc) from (select customer toko, max(city) city, max(salesman) s, sum(om) om, sum(om-hpp) pr from f group by customer) x),'[]'),
  'by_sales', coalesce((select jsonb_agg(jsonb_build_object('s',sc.salesman,'om',coalesce(fs.om,0),'pr',coalesce(fs.pr,0),'t',coalesce(ts.t,0)) order by fs.om desc nulls last)
               from sc left join fs on fs.s=sc.salesman left join ts on ts.s=sc.salesman),'[]'),
  'matrix', coalesce((select jsonb_agg(jsonb_build_object('s',k.s,'m',k.m,'om',coalesce(mx.om,0),'pr',coalesce(mx.pr,0),'t',coalesce(tg2.t,0)))
               from (select s, m from mx union select salesman, month from tg) k
               left join mx on mx.s=k.s and mx.m=k.m
               left join (select salesman s, month m, sum(tgt) t from tg group by 1,2) tg2 on tg2.s=k.s and tg2.m=k.m),'[]'),
  'cable', coalesce((select jsonb_agg(x) from (select kabel k, coalesce(cabang,'Lainnya') c, sum(meter) meter from f where kabel is not null group by 1,2) x),'[]'),
  'sales_kabel', coalesce((select jsonb_agg(jsonb_build_array(salesman, kabel, m)) from (select salesman, kabel, sum(meter) m from f where kabel is not null and salesman is not null group by 1,2) x),'[]'),
  'sales_group', coalesce((select jsonb_agg(jsonb_build_array(salesman, hpp_group, om, pr)) from (select salesman, hpp_group, sum(om) om, sum(om-hpp) pr from f where salesman is not null group by 1,2) x),'[]'),
  'sales_opts', coalesce((select jsonb_agg(distinct x) from (select salesman x from yr where salesman is not null union select salesman from public.targets where year=p_year) z),'[]'),
  -- Nama HPP: yang ada penjualannya untuk salesman + kota + bulan terpilih (+ yang sedang dipilih)
  'group_opts', coalesce((select jsonb_agg(distinct g) from (
      select hpp_group g from yr
       where (p_salesman is null or cardinality(p_salesman)=0 or salesman = any(p_salesman))
         and (p_city is null or cardinality(p_city)=0 or city = any(p_city))
         and (p_months is null or month = any(p_months))
      union select unnest(p_group)) z),'[]'),
  -- Kota: yang ada penjualannya untuk salesman + Nama HPP + bulan terpilih (+ yang sedang dipilih)
  'city_opts', coalesce((select jsonb_agg(distinct c) from (
      select city c from yr
       where (p_salesman is null or cardinality(p_salesman)=0 or salesman = any(p_salesman))
         and (p_group is null or cardinality(p_group)=0 or hpp_group = any(p_group))
         and (p_months is null or month = any(p_months))
      union select unnest(p_city)) z where c is not null),'[]'),
  'updated', public.data_updated()
) $function$;
