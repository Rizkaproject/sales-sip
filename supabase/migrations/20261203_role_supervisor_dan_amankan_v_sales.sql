-- v_sales ikut aturan RLS pengguna yang membaca.
-- Sebelumnya view ini berjalan sebagai pemiliknya (postgres), jadi RLS sales_lines terlewati
-- dan anon (tanpa login) bisa membaca semua baris penjualan.
alter view public.v_sales set (security_invoker = on);
revoke all on public.v_sales from anon;

-- Role supervisor: boleh melihat beberapa salesman.
-- profiles.salesman berisi nama dipisah ';' dan dibaca oleh my_salesmen() di semua policy RLS.
alter table public.profiles drop constraint profiles_role_check;
alter table public.profiles add constraint profiles_role_check
  check (role = any (array['admin','manager','supervisor','sales']));
