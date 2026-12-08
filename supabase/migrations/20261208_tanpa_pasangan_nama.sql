-- Nama salesman langsung mengikuti Accurate: tidak ada lagi "pasangan nama" (salesman_map).
-- Target diisi per nama Accurate. Akun sales/supervisor dicentang nama-nama Accurate yang boleh dilihat.
-- Tabel salesman_map tetap ada (kosong) supaya view/fungsi lama tetap jalan; isinya dicadangkan dulu.

create table if not exists private.salesman_map_backup as
  select m.*, now() as dicadangkan from public.salesman_map m where false;
insert into private.salesman_map_backup select m.*, now() from public.salesman_map m;

-- Nama target yang bukan nama Accurate diganti ke nama Accurate pasangannya:
-- kalau pasangannya satu nama -> nama itu; kalau beberapa -> nama tanpa tanda kurung (misal "Eswin").
-- Nama target yang sudah sama dengan nama Accurate tidak diubah. Yang tidak punya pasangan dibiarkan (admin yang memutuskan).
with raw as (
  select salesman n from public.sales_lines where salesman is not null union
  select customer_salesman from public.sales_lines where customer_salesman is not null union
  select default_salesman from public.customers where default_salesman is not null),
g as (select nama, array_agg(accurate_name order by accurate_name) a,
             array_agg(accurate_name order by accurate_name) filter (where accurate_name not like '%(%') plain
      from public.salesman_map group by nama),
c as (select nama, case when cardinality(a) = 1 then a[1] when cardinality(plain) = 1 then plain[1] end cand
      from g where nama not in (select n from raw))
update public.targets t set salesman = c.cand
from c
where t.salesman = c.nama and c.cand is not null
  and not exists (select 1 from public.targets x where x.year = t.year and x.salesman = c.cand);

-- Akses pengguna ikut diganti dengan aturan yang sama
with g as (select nama, array_agg(accurate_name order by accurate_name) a,
                  array_agg(accurate_name order by accurate_name) filter (where accurate_name not like '%(%') plain
           from public.salesman_map group by nama),
c as (select nama, coalesce(case when cardinality(a) = 1 then a[1] when cardinality(plain) = 1 then plain[1] end, nama) cand from g)
update public.profiles p set salesman = (
    select string_agg(distinct coalesce((select cand from c where c.nama = btrim(x)), btrim(x)), ';')
    from unnest(string_to_array(p.salesman, ';')) x where btrim(x) <> '')
where p.salesman is not null and p.salesman <> '';

delete from public.salesman_map;

-- Daftar semua nama salesman yang ada di Accurate (dari faktur dan dari data pelanggan),
-- untuk pilihan di target dan di akun pengguna: [nama, jumlah baris penjualan, tanggal terakhir]
create or replace function public.salesman_list()
returns jsonb language plpgsql stable security definer set search_path to 'public' as $function$
begin
  if coalesce(my_role(), '') not in ('admin', 'manager') then raise exception 'Khusus admin'; end if;
  return coalesce((
    with raw as (
      select salesman n, trans_date d from public.sales_lines where salesman is not null
      union all select customer_salesman, trans_date from public.sales_lines where customer_salesman is not null
      union all select default_salesman, null from public.customers where default_salesman is not null)
    select jsonb_agg(jsonb_build_array(n, c, d) order by n)
    from (select n, count(d) c, max(d) d from raw group by n) x
  ), '[]'::jsonb);
end $function$;
revoke all on function public.salesman_list() from public, anon;
grant execute on function public.salesman_list() to authenticated;

-- Ganti nama / hapus target: tanpa urusan pasangan nama lagi
create or replace function public.rename_salesman(p_old text, p_new text)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare
  v_new text := regexp_replace(btrim(coalesce(p_new, '')), '\s+', ' ', 'g');
  n_t int; n_p int;
begin
  if coalesce(my_role(), '') <> 'admin' then raise exception 'Khusus admin'; end if;
  if v_new = '' then raise exception 'Nama baru belum diisi'; end if;
  if v_new = p_old then raise exception 'Nama baru sama dengan nama lama'; end if;
  if not exists (select 1 from public.targets where salesman = p_old) then raise exception 'Nama % tidak ada di daftar target', p_old; end if;
  if exists (select 1 from public.targets a join public.targets b on b.year = a.year and b.salesman = v_new where a.salesman = p_old) then
    raise exception 'Nama % sudah ada di daftar target', v_new;
  end if;
  update public.targets set salesman = v_new where salesman = p_old;
  get diagnostics n_t = row_count;
  update public.profiles set salesman = (
      select string_agg(case when btrim(x) = p_old then v_new else btrim(x) end, ';')
      from unnest(string_to_array(salesman, ';')) x where btrim(x) <> '')
    where p_old = any (select btrim(x) from unnest(string_to_array(salesman, ';')) x);
  get diagnostics n_p = row_count;
  insert into public.change_log (by_name, action)
  values ((select nama from public.profiles where id = auth.uid()), format('mengganti nama salesman %s menjadi %s', p_old, v_new));
  return jsonb_build_object('targets', n_t, 'pengguna', n_p);
end $function$;

create or replace function public.delete_target_salesman(p_year int, p_name text)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare n_p int;
begin
  if coalesce(my_role(), '') <> 'admin' then raise exception 'Khusus admin'; end if;
  delete from public.targets where year = p_year and salesman = p_name;
  if not found then raise exception 'Nama % tidak ada di target %', p_name, p_year; end if;
  select count(*) into n_p from public.profiles
   where p_name = any (select btrim(x) from unnest(string_to_array(salesman, ';')) x);
  insert into public.change_log (by_name, action)
  values ((select nama from public.profiles where id = auth.uid()), format('menghapus salesman %s dari target %s', p_name, p_year));
  return jsonb_build_object('pengguna', n_p);
end $function$;

insert into public.change_log (by_name, action)
values ('Sistem', 'pasangan nama salesman dihapus; nama mengikuti Accurate, nama target disesuaikan');
