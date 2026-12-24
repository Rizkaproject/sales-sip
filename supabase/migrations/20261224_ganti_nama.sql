-- Diterapkan 24 Des 2026. Setiap pengguna boleh mengganti nama tampilannya sendiri.
-- Hanya kolom nama akun sendiri; role dan nama salesman Accurate tidak bisa diubah lewat sini.
create or replace function public.set_my_name(p_nama text) returns text
language plpgsql security definer set search_path = public as $$
declare v text := btrim(regexp_replace(coalesce(p_nama, ''), '\s+', ' ', 'g')); lama text;
begin
  if auth.uid() is null or coalesce(my_role(), '') = '' then raise exception 'Belum login'; end if;
  if char_length(v) < 3 or char_length(v) > 40 then raise exception 'Nama harus 3 sampai 40 huruf'; end if;
  if exists (select 1 from public.profiles where id <> auth.uid() and lower(nama) = lower(v)) then
    raise exception 'Nama itu sudah dipakai akun lain';
  end if;
  select nama into lama from public.profiles where id = auth.uid();
  if lama is distinct from v then
    update public.profiles set nama = v where id = auth.uid();
    insert into public.change_log (by_name, action) values (v, format('mengganti nama akun dari "%s" menjadi "%s"', lama, v));
  end if;
  return v;
end $$;
revoke all on function public.set_my_name(text) from public, anon;
grant execute on function public.set_my_name(text) to authenticated;
