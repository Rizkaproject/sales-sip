-- Ganti nama / hapus salesman di daftar target (menu Administrator > Rumus & target).
-- Khusus admin. Semua perubahan dalam satu transaksi supaya tidak ada yang tertinggal.

-- Ganti nama: di target SEMUA tahun, di pasangan nama (salesman_map.nama),
-- dan di akses pengguna (profiles.salesman, dipisah ';').
-- Kalau nama lama juga persis nama di Accurate (tergabung otomatis tanpa dipasangkan),
-- dibuatkan pasangan nama lama -> nama baru supaya omsetnya tetap tergabung.
create or replace function public.rename_salesman(p_old text, p_new text)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare
  v_new text := regexp_replace(btrim(coalesce(p_new, '')), '\s+', ' ', 'g');
  n_t int; n_m int; n_p int; v_auto boolean := false;
begin
  if coalesce(my_role(), '') <> 'admin' then raise exception 'Khusus admin'; end if;
  if v_new = '' then raise exception 'Nama baru belum diisi'; end if;
  if v_new = p_old then raise exception 'Nama baru sama dengan nama lama'; end if;
  if not exists (select 1 from public.targets where salesman = p_old) then raise exception 'Nama % tidak ada di daftar target', p_old; end if;
  if exists (select 1 from public.targets a join public.targets b on b.year = a.year and b.salesman = v_new where a.salesman = p_old) then
    raise exception 'Nama % sudah ada di daftar target', v_new;
  end if;

  -- nama lama dipakai langsung di Accurate dan belum punya pasangan -> pasangkan ke nama baru
  if not exists (select 1 from public.salesman_map where accurate_name = p_old)
     and (exists (select 1 from public.sales_lines where salesman = p_old or customer_salesman = p_old limit 1)
          or exists (select 1 from public.customers where default_salesman = p_old limit 1)) then
    insert into public.salesman_map (accurate_name, nama) values (p_old, v_new);
    v_auto := true;
  end if;

  update public.targets set salesman = v_new where salesman = p_old;
  get diagnostics n_t = row_count;
  update public.salesman_map set nama = v_new where nama = p_old;
  get diagnostics n_m = row_count;
  update public.profiles set salesman = (
      select string_agg(case when btrim(x) = p_old then v_new else btrim(x) end, ';')
      from unnest(string_to_array(salesman, ';')) x where btrim(x) <> '')
    where p_old = any (select btrim(x) from unnest(string_to_array(salesman, ';')) x);
  get diagnostics n_p = row_count;

  insert into public.change_log (by_name, action)
  values ((select nama from public.profiles where id = auth.uid()), format('mengganti nama salesman %s menjadi %s', p_old, v_new));
  return jsonb_build_object('targets', n_t, 'pasangan', n_m, 'pengguna', n_p, 'pasangan_baru', v_auto);
end $function$;

-- Hapus dari target tahun itu. Kalau nama itu tidak dipakai lagi di target tahun mana pun,
-- pasangan namanya juga dilepas (nama Accurate-nya muncul lagi di "belum dipasangkan").
-- Akses pengguna tidak diubah; jumlah pengguna yang masih memakai nama itu dikembalikan sebagai peringatan.
create or replace function public.delete_target_salesman(p_year int, p_name text)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare n_m int := 0; n_p int;
begin
  if coalesce(my_role(), '') <> 'admin' then raise exception 'Khusus admin'; end if;
  delete from public.targets where year = p_year and salesman = p_name;
  if not found then raise exception 'Nama % tidak ada di target %', p_name, p_year; end if;
  if not exists (select 1 from public.targets where salesman = p_name) then
    delete from public.salesman_map where nama = p_name;
    get diagnostics n_m = row_count;
  end if;
  select count(*) into n_p from public.profiles
   where p_name = any (select btrim(x) from unnest(string_to_array(salesman, ';')) x);
  insert into public.change_log (by_name, action)
  values ((select nama from public.profiles where id = auth.uid()), format('menghapus salesman %s dari target %s', p_name, p_year));
  return jsonb_build_object('pasangan_dilepas', n_m, 'pengguna', n_p);
end $function$;

revoke all on function public.rename_salesman(text, text) from public, anon;
revoke all on function public.delete_target_salesman(int, text) from public, anon;
grant execute on function public.rename_salesman(text, text) to authenticated;
grant execute on function public.delete_target_salesman(int, text) to authenticated;
