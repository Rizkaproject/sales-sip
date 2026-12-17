-- Dipasang 17 Des 2026 (disetujui admin).
-- KPI kunjungan sales: rumus dihitung di database, target angka diatur admin di Pengaturan (settings.kpi_kunjungan).
-- Target sengaja KOSONG (null) sampai atasan memutuskan: tampilan tetap jalan tanpa target, warna hanya muncul kalau target diisi.
--
-- Rumus (per orang, untuk rentang tanggal yang dipilih; kunjungan = bukan "tanpa kunjungan"/remote):
--   hari_aktif       = jumlah hari (WIB) yang ada kunjungannya
--   kunjungan_per_hari = kunjungan ÷ hari_aktif                         -> dibanding target visit_per_day
--   toko_aktif       = pelanggan milik salesman orang itu yang membeli dalam toko_aktif_hari terakhir (default 90)
--   cakupan          = toko_aktif yang dikunjungi ÷ toko_aktif             -> dibanding cakupan_pct
--   efektif          = kunjungan berjenis jenis_efektif ATAU punya pesanan dari sales (sales_orders.visit_id) ÷ kunjungan -> dibanding efektif_pct
--   tanpa_lokasi     = kunjungan tanpa GPS ÷ kunjungan (kualitas data)
--   calon_baru / calon_jadi = calon pelanggan dicatat / dihubungkan ke pelanggan Accurate pada rentang itu

insert into public.settings(key, value)
values ('kpi_kunjungan', jsonb_build_object(
  'visit_per_day', null, 'cakupan_pct', null, 'efektif_pct', null,
  'toko_aktif_hari', 90, 'jenis_efektif', jsonb_build_array('Order', 'Order by Sales')))
on conflict (key) do nothing;

create or replace function public.kpi_kunjungan(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  me public.profiles; cfg jsonb; aktif_hari int; efektif text[]; t0 timestamptz; t1 timestamptz; rows jsonb;
begin
  select * into me from public.profiles where id = auth.uid();
  if me.id is null then raise exception 'Belum login'; end if;
  if coalesce(me.role, '') not in ('admin', 'manager', 'supervisor') then raise exception 'Tidak diizinkan'; end if;
  cfg := coalesce((select value from public.settings where key = 'kpi_kunjungan'), '{}'::jsonb);
  aktif_hari := coalesce((cfg->>'toko_aktif_hari')::int, 90);
  efektif := case when cfg ? 'jenis_efektif' then array(select jsonb_array_elements_text(cfg->'jenis_efektif'))
                  else array['Order', 'Order by Sales'] end;
  t0 := p_from::timestamp at time zone 'Asia/Jakarta';
  t1 := (p_to + 1)::timestamp at time zone 'Asia/Jakarta';

  with v as (
    select v.*, (v.in_at at time zone 'Asia/Jakarta')::date d
    from public.visits v
    where v.in_at >= t0 and v.in_at < t1
      and (me.role in ('admin', 'manager') or v.salesman = any (public.my_salesmen()))
  ), who as (
    select v.user_id, coalesce(max(v.user_name), max(v.salesman)) nama,
           count(*) filter (where not v.remote) kunjungan,
           count(*) filter (where v.remote) tanpa_kunjungan,
           count(distinct v.d) filter (where not v.remote) hari_aktif,
           count(distinct v.customer_no) filter (where not v.remote and v.customer_no is not null) toko_unik,
           count(*) filter (where not v.remote and (v.visit_type = any (efektif)
                 or exists (select 1 from public.sales_orders o where o.visit_id = v.id))) efektif,
           count(*) filter (where not v.remote and v.in_lat is null) tanpa_lokasi,
           round((avg(extract(epoch from v.out_at - v.in_at) / 60) filter (where not v.remote and v.out_at is not null))::numeric, 1) rata_menit,
           array_agg(distinct v.customer_no) filter (where not v.remote and v.customer_no is not null) dikunjungi
    from v group by v.user_id
  ), x as (
    select w.*, pr.salesman nama_sales,
      (select count(*) from public.prospects p where p.created_by = w.user_id and p.created_at >= t0 and p.created_at < t1) calon_baru,
      (select count(*) from public.prospects p where p.created_by = w.user_id and p.linked_at >= t0 and p.linked_at < t1) calon_jadi
    from who w left join public.profiles pr on pr.id = w.user_id
  ), y as (
    select x.*,
      case when x.nama_sales is null or btrim(x.nama_sales) = '' then null else
        (select count(*) from public.customers c
         where c.default_salesman = any (string_to_array(regexp_replace(x.nama_sales, '\s*;\s*', ';', 'g'), ';'))
           and exists (select 1 from public.sales_lines l where l.customer_id = c.id and not coalesce(l.is_return, false)
                       and l.trans_date >= (now() at time zone 'Asia/Jakarta')::date - aktif_hari)) end toko_aktif,
      case when x.nama_sales is null or btrim(x.nama_sales) = '' then null else
        (select count(*) from public.customers c
         where c.default_salesman = any (string_to_array(regexp_replace(x.nama_sales, '\s*;\s*', ';', 'g'), ';'))
           and c.customer_no = any (coalesce(x.dikunjungi, '{}'))
           and exists (select 1 from public.sales_lines l where l.customer_id = c.id and not coalesce(l.is_return, false)
                       and l.trans_date >= (now() at time zone 'Asia/Jakarta')::date - aktif_hari)) end toko_tersentuh
    from x
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'user_id', y.user_id, 'nama', y.nama, 'kunjungan', y.kunjungan, 'tanpa_kunjungan', y.tanpa_kunjungan,
      'hari_aktif', y.hari_aktif, 'toko_unik', y.toko_unik, 'efektif', y.efektif, 'tanpa_lokasi', y.tanpa_lokasi,
      'rata_menit', y.rata_menit, 'calon_baru', y.calon_baru, 'calon_jadi', y.calon_jadi,
      'toko_aktif', y.toko_aktif, 'toko_tersentuh', y.toko_tersentuh) order by y.nama), '[]'::jsonb)
  into rows from y;

  return jsonb_build_object('targets', cfg, 'rows', rows, 'from', p_from, 'to', p_to);
end $$;
revoke all on function public.kpi_kunjungan(date, date) from public, anon;
grant execute on function public.kpi_kunjungan(date, date) to authenticated;
