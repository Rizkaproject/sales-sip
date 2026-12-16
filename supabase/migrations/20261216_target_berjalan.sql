-- Target berjalan untuk halaman Pencapaian (warna sadar tanggal). Diterapkan 16 Des 2026.
-- m = porsi bulan yang sudah lewat (tgl berjalan ÷ jumlah hari; bulan lalu = 1; bulan depan = 0)
-- y = porsi target TAHUN yang seharusnya sudah tercapai sampai hari ini (jumlah pct_target bulan lalu + porsi bulan ini × m)
-- Dipakai untuk membandingkan pencapaian dengan "target berjalan", bukan dengan target penuh.
create or replace function public.achievement_pace(p_year int, p_month int)
returns jsonb language sql stable security definer set search_path = public as $$
  with t as (select (now() at time zone 'Asia/Jakarta')::date d),
  f as (
    select case
      when make_date(p_year, p_month, 1) < date_trunc('month', t.d)::date then 1.0
      when make_date(p_year, p_month, 1) > t.d then 0.0
      else extract(day from t.d)::numeric / extract(day from (date_trunc('month', t.d) + interval '1 month - 1 day'))::numeric
    end f, extract(day from t.d)::int dnow,
    extract(day from (date_trunc('month', t.d) + interval '1 month - 1 day'))::int dmax,
    make_date(p_year, p_month, 1) = date_trunc('month', t.d)::date iscur
    from t
  )
  select jsonb_build_object(
    'm', round(f.f, 4),
    'y', round((coalesce((select sum(pct_target) from public.month_rules where year = p_year and month < p_month), 0)
        + coalesce((select pct_target from public.month_rules where year = p_year and month = p_month), 0) * f.f) / 100.0, 4),
    'day', f.dnow, 'days', f.dmax, 'cur', f.iscur)
  from f
$$;
revoke all on function public.achievement_pace(int, int) from public, anon;
grant execute on function public.achievement_pace(int, int) to authenticated;
