-- Kunjungan sales: check-in & check-out ke toko (pelanggan Accurate atau calon pelanggan).
-- Jam diambil dari server (bukan dari HP) supaya tidak bisa diubah. Lokasi GPS dicatat saja, belum dicek jaraknya.
-- Semua penulisan lewat fungsi (security definer), jadi aturan "satu kunjungan terbuka per akun" selalu berlaku.

create table if not exists public.visit_types (
  name text primary key,
  sort int not null default 0,
  active boolean not null default true
);
insert into public.visit_types (name, sort) values
  ('Visit', 1), ('Order', 2), ('Order by Sales', 3), ('Order by WA', 4),
  ('Titip Tagihan', 5), ('Tukar TT/Tagihan', 6), ('Planning', 7), ('Failed Visit', 8)
on conflict (name) do nothing;

-- Calon pelanggan: toko yang belum ada di Accurate. Setelah jadi pelanggan, dihubungkan ke nomor pelanggan Accurate.
create table if not exists public.prospects (
  id bigint generated always as identity primary key,
  name text not null,
  address text,
  phone text,
  salesman text not null,
  created_by uuid default auth.uid() references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  customer_no text,
  linked_at timestamptz,
  linked_by text
);

create table if not exists public.visits (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles(id) on delete cascade,
  user_name text,
  salesman text not null,
  customer_no text,
  prospect_id bigint references public.prospects(id) on delete set null,
  cust_name text not null,
  in_at timestamptz not null default now(),
  in_lat double precision, in_lng double precision, in_acc real,
  out_at timestamptz,
  out_lat double precision, out_lng double precision, out_acc real,
  visit_type text,
  note text,
  next_note text,                          -- pengingat untuk kunjungan berikutnya ke toko yang sama
  remote boolean not null default false,   -- dicatat tanpa datang ke toko (misalnya order lewat WA)
  check (customer_no is not null or prospect_id is not null)
);
create index if not exists visits_customer on public.visits (customer_no, in_at desc);
create unique index if not exists visits_satu_terbuka on public.visits (user_id) where out_at is null;
create index if not exists visits_in_at on public.visits (in_at);
create index if not exists visits_salesman on public.visits (salesman, in_at);
create index if not exists visits_prospect on public.visits (prospect_id);
-- untuk kota terakhir & order pertama per pelanggan
create index if not exists sales_lines_cust_date on public.sales_lines (customer_id, trans_date desc);

alter table public.visit_types enable row level security;
alter table public.prospects enable row level security;
alter table public.visits enable row level security;

-- Baca: admin & manager semua; supervisor nama-nama yang dicentang; sales punya sendiri
drop policy if exists "baca jenis kunjungan" on public.visit_types;
create policy "baca jenis kunjungan" on public.visit_types for select to authenticated using (true);
drop policy if exists "baca kunjungan" on public.visits;
create policy "baca kunjungan" on public.visits for select to authenticated using (
  (select my_role()) in ('admin', 'manager') or user_id = (select auth.uid())
  or ((select my_role()) = 'supervisor' and salesman = any ((select my_salesmen())::text[])));
drop policy if exists "baca calon pelanggan" on public.prospects;
create policy "baca calon pelanggan" on public.prospects for select to authenticated using (
  (select my_role()) in ('admin', 'manager') or created_by = (select auth.uid())
  or salesman = any ((select my_salesmen())::text[]));

-- Daftar toko untuk check-in: [no, nama, salesman default, kota terakhir, milik saya?]
-- Sales & supervisor hanya toko dari nama salesman Accurate di akunnya; admin & manager semua toko.
create or replace function public.visit_customers()
returns jsonb language sql stable security definer set search_path to 'public' as $function$
  with kota as (
    select distinct on (customer_id) customer_id, city from public.sales_lines
    where customer_id is not null order by customer_id, trans_date desc)
  select coalesce(jsonb_agg(jsonb_build_array(c.customer_no, c.name, c.default_salesman, k.city,
           c.default_salesman = any (my_salesmen())) order by c.name), '[]'::jsonb)
  from public.customers c left join kota k on k.customer_id = c.id
  where auth.uid() is not null and c.customer_no is not null
    and (my_role() in ('admin', 'manager') or c.default_salesman = any (my_salesmen()))
$function$;

-- Check-in. p_customer_no = pelanggan Accurate, atau p_prospect_id = calon pelanggan lama,
-- atau p_new = {name, address, phone} untuk calon pelanggan baru.
create or replace function public.visit_checkin(p_customer_no text default null, p_prospect_id bigint default null,
  p_new jsonb default null, p_lat double precision default null, p_lng double precision default null, p_acc real default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare
  me public.profiles; mine text[]; v_sm text; v_name text; v_no text; v_pid bigint; v_id bigint;
begin
  select * into me from public.profiles where id = auth.uid();
  if me.id is null then raise exception 'Belum login'; end if;
  if exists (select 1 from public.visits where user_id = me.id and out_at is null) then
    raise exception 'Masih ada kunjungan yang belum check-out. Check-out dulu, ya.';
  end if;
  mine := my_salesmen();
  if p_customer_no is not null then
    select c.name, c.customer_no, c.default_salesman into v_name, v_no, v_sm from public.customers c where c.customer_no = p_customer_no;
    if v_no is null then raise exception 'Pelanggan tidak ditemukan'; end if;
    if coalesce(me.role, '') not in ('admin', 'manager') and not coalesce(v_sm = any (mine), false) then
      raise exception 'Toko ini bukan toko dari akun Anda';
    end if;
  elsif p_prospect_id is not null then
    select p.name, p.salesman, p.customer_no into v_name, v_sm, v_no from public.prospects p where p.id = p_prospect_id;
    if v_name is null then raise exception 'Calon pelanggan tidak ditemukan'; end if;
    if coalesce(me.role, '') not in ('admin', 'manager') and not (coalesce(v_sm = any (mine), false)
       or exists (select 1 from public.prospects where id = p_prospect_id and created_by = me.id)) then
      raise exception 'Calon pelanggan ini bukan dari akun Anda';
    end if;
    v_pid := p_prospect_id;
  elsif p_new is not null then
    v_name := regexp_replace(btrim(coalesce(p_new->>'name', '')), '\s+', ' ', 'g');
    if v_name = '' then raise exception 'Nama toko belum diisi'; end if;
    v_sm := coalesce(mine[1], me.nama);
    insert into public.prospects (name, address, phone, salesman, created_by)
    values (v_name, nullif(btrim(p_new->>'address'), ''), nullif(btrim(p_new->>'phone'), ''), v_sm, me.id)
    returning id into v_pid;
  else
    raise exception 'Pilih toko dulu';
  end if;
  -- Kunjungan dicatat atas nama salesman akun ini; kalau toko milik salah satu nama akun ini, pakai nama itu
  if v_sm is null or not (v_sm = any (mine)) then v_sm := coalesce(mine[1], me.nama); end if;
  insert into public.visits (user_id, user_name, salesman, customer_no, prospect_id, cust_name, in_lat, in_lng, in_acc)
  values (me.id, me.nama, v_sm, v_no, v_pid, v_name, p_lat, p_lng, p_acc)
  returning id into v_id;
  return jsonb_build_object('id', v_id);
end $function$;

-- p_next = pengingat untuk kunjungan berikutnya (muncul saat check-in lagi ke toko yang sama)
create or replace function public.visit_checkout(p_id bigint, p_type text, p_note text default null,
  p_lat double precision default null, p_lng double precision default null, p_acc real default null, p_next text default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
begin
  if not exists (select 1 from public.visit_types where name = p_type) then raise exception 'Pilih jenis kunjungan dulu'; end if;
  update public.visits set out_at = now(), out_lat = p_lat, out_lng = p_lng, out_acc = p_acc,
         visit_type = p_type, note = nullif(btrim(coalesce(p_note, '')), ''), next_note = nullif(btrim(coalesce(p_next, '')), '')
   where id = p_id and user_id = auth.uid() and out_at is null;
  if not found then raise exception 'Kunjungan tidak ditemukan atau sudah check-out'; end if;
  return jsonb_build_object('ok', true);
end $function$;

-- Catat tanpa kunjungan (misalnya toko order lewat WA ke sales): langsung selesai, tanpa lokasi.
-- Tidak mengganggu kunjungan yang sedang terbuka.
create or replace function public.visit_remote(p_type text, p_customer_no text default null, p_prospect_id bigint default null,
  p_new jsonb default null, p_note text default null, p_next text default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare
  me public.profiles; mine text[]; v_sm text; v_name text; v_no text; v_pid bigint; v_id bigint;
begin
  select * into me from public.profiles where id = auth.uid();
  if me.id is null then raise exception 'Belum login'; end if;
  if not exists (select 1 from public.visit_types where name = p_type) then raise exception 'Pilih jenis dulu'; end if;
  mine := my_salesmen();
  if p_customer_no is not null then
    select c.name, c.customer_no, c.default_salesman into v_name, v_no, v_sm from public.customers c where c.customer_no = p_customer_no;
    if v_no is null then raise exception 'Pelanggan tidak ditemukan'; end if;
    if coalesce(me.role, '') not in ('admin', 'manager') and not coalesce(v_sm = any (mine), false) then
      raise exception 'Toko ini bukan toko dari akun Anda';
    end if;
  elsif p_prospect_id is not null then
    select p.name, p.salesman, p.customer_no into v_name, v_sm, v_no from public.prospects p where p.id = p_prospect_id;
    if v_name is null then raise exception 'Calon pelanggan tidak ditemukan'; end if;
    if coalesce(me.role, '') not in ('admin', 'manager') and not (coalesce(v_sm = any (mine), false)
       or exists (select 1 from public.prospects where id = p_prospect_id and created_by = me.id)) then
      raise exception 'Calon pelanggan ini bukan dari akun Anda';
    end if;
    v_pid := p_prospect_id;
  elsif p_new is not null then
    v_name := regexp_replace(btrim(coalesce(p_new->>'name', '')), '\s+', ' ', 'g');
    if v_name = '' then raise exception 'Nama toko belum diisi'; end if;
    v_sm := coalesce(mine[1], me.nama);
    insert into public.prospects (name, address, phone, salesman, created_by)
    values (v_name, nullif(btrim(p_new->>'address'), ''), nullif(btrim(p_new->>'phone'), ''), v_sm, me.id)
    returning id into v_pid;
  else
    raise exception 'Pilih toko dulu';
  end if;
  if v_sm is null or not (v_sm = any (mine)) then v_sm := coalesce(mine[1], me.nama); end if;
  insert into public.visits (user_id, user_name, salesman, customer_no, prospect_id, cust_name, in_at, out_at,
                             visit_type, note, next_note, remote)
  values (me.id, me.nama, v_sm, v_no, v_pid, v_name, now(), now(), p_type,
          nullif(btrim(coalesce(p_note, '')), ''), nullif(btrim(coalesce(p_next, '')), ''), true)
  returning id into v_id;
  return jsonb_build_object('id', v_id);
end $function$;

-- Catatan & pengingat dari kunjungan sebelumnya ke toko yang sama (siapa pun salesnya), 5 terakhir
create or replace function public.visit_history(p_customer_no text default null, p_prospect_id bigint default null, p_skip bigint default null)
returns jsonb language sql stable security definer set search_path to 'public' as $function$
  select coalesce(jsonb_agg(jsonb_build_object('at', x.in_at, 'by', x.user_name, 'type', x.visit_type,
           'note', x.note, 'next', x.next_note, 'remote', x.remote) order by x.in_at desc), '[]'::jsonb)
  from (select * from public.visits v
        where auth.uid() is not null and v.out_at is not null and v.id is distinct from p_skip
          and ((p_customer_no is not null and v.customer_no = p_customer_no)
            or (p_prospect_id is not null and v.prospect_id = p_prospect_id))
        order by v.in_at desc limit 5) x
$function$;

-- Batalkan check-in yang salah pilih toko (hanya yang masih terbuka, milik sendiri)
create or replace function public.visit_cancel(p_id bigint)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare v_pid bigint;
begin
  delete from public.visits where id = p_id and user_id = auth.uid() and out_at is null returning prospect_id into v_pid;
  if not found then raise exception 'Kunjungan tidak ditemukan atau sudah check-out'; end if;
  -- calon pelanggan yang baru dibuat dan belum pernah dikunjungi lagi ikut dihapus
  if v_pid is not null and not exists (select 1 from public.visits where prospect_id = v_pid) then
    delete from public.prospects where id = v_pid and created_by = auth.uid() and customer_no is null;
  end if;
  return jsonb_build_object('ok', true);
end $function$;

-- Hubungkan calon pelanggan ke pelanggan Accurate (setelah toko itu dibuat di Accurate / sudah order).
-- Boleh admin, atau sales/supervisor pemilik calon pelanggan itu. p_customer_no null = lepaskan lagi.
create or replace function public.prospect_link(p_id bigint, p_customer_no text)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare p public.prospects;
begin
  select * into p from public.prospects where id = p_id;
  if p.id is null then raise exception 'Calon pelanggan tidak ditemukan'; end if;
  if coalesce(my_role(), '') <> 'admin' and not (p.created_by = auth.uid() or p.salesman = any (my_salesmen())) then
    raise exception 'Tidak punya akses';
  end if;
  if p_customer_no is not null and not exists (select 1 from public.customers where customer_no = p_customer_no) then
    raise exception 'Pelanggan Accurate tidak ditemukan';
  end if;
  update public.prospects set customer_no = p_customer_no,
         linked_at = case when p_customer_no is null then null else now() end,
         linked_by = case when p_customer_no is null then null else (select nama from public.profiles where id = auth.uid()) end
   where id = p_id;
  update public.visits set customer_no = p_customer_no where prospect_id = p_id;
  insert into public.change_log (by_name, action)
  values ((select nama from public.profiles where id = auth.uid()),
          case when p_customer_no is null then format('melepas calon pelanggan %s dari pelanggan Accurate', p.name)
               else format('menghubungkan calon pelanggan %s ke pelanggan Accurate %s', p.name, p_customer_no) end);
  return jsonb_build_object('ok', true);
end $function$;

-- Daftar calon pelanggan + jumlah kunjungan + order pertama (dan omset) sejak dicatat sebagai calon pelanggan
create or replace function public.prospect_list()
returns jsonb language sql stable security definer set search_path to 'public' as $function$
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', p.id, 'name', p.name, 'address', p.address, 'phone', p.phone, 'salesman', p.salesman,
      'created_at', p.created_at, 'customer_no', p.customer_no, 'cust_name', c.name, 'linked_by', p.linked_by,
      'visits', (select count(*) from public.visits v where v.prospect_id = p.id),
      'last_visit', (select max(in_at) from public.visits v where v.prospect_id = p.id),
      'first_order', o.d, 'omset', o.om) order by p.created_at desc), '[]'::jsonb)
  from public.prospects p
  left join public.customers c on c.customer_no = p.customer_no
  left join lateral (select min(s.trans_date) d, sum(s.amount) om from public.sales_lines s
                     where c.id is not null and s.customer_id = c.id
                       and s.trans_date >= (p.created_at at time zone 'Asia/Jakarta')::date) o on true
  where my_role() in ('admin', 'manager') or p.created_by = auth.uid() or p.salesman = any (my_salesmen())
$function$;

-- Admin mengatur daftar jenis kunjungan (urutan = urutan daftar; yang dihapus jadi tidak aktif)
create or replace function public.set_visit_types(p_names text[])
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare i int;
begin
  if coalesce(my_role(), '') <> 'admin' then raise exception 'Khusus admin'; end if;
  if coalesce(array_length(p_names, 1), 0) = 0 then raise exception 'Minimal satu jenis kunjungan'; end if;
  update public.visit_types set active = false;
  for i in 1 .. array_length(p_names, 1) loop
    if btrim(p_names[i]) <> '' then
      insert into public.visit_types (name, sort, active) values (btrim(p_names[i]), i, true)
      on conflict (name) do update set sort = excluded.sort, active = true;
    end if;
  end loop;
  insert into public.change_log (by_name, action)
  values ((select nama from public.profiles where id = auth.uid()), 'mengubah daftar jenis kunjungan');
  return jsonb_build_object('ok', true);
end $function$;

revoke all on function public.visit_customers() from public, anon;
revoke all on function public.visit_checkin(text, bigint, jsonb, double precision, double precision, real) from public, anon;
revoke all on function public.visit_checkout(bigint, text, text, double precision, double precision, real, text) from public, anon;
revoke all on function public.visit_cancel(bigint) from public, anon;
revoke all on function public.visit_remote(text, text, bigint, jsonb, text, text) from public, anon;
revoke all on function public.visit_history(text, bigint, bigint) from public, anon;
revoke all on function public.prospect_link(bigint, text) from public, anon;
revoke all on function public.prospect_list() from public, anon;
revoke all on function public.set_visit_types(text[]) from public, anon;
grant execute on function public.visit_customers() to authenticated;
grant execute on function public.visit_checkin(text, bigint, jsonb, double precision, double precision, real) to authenticated;
grant execute on function public.visit_checkout(bigint, text, text, double precision, double precision, real, text) to authenticated;
grant execute on function public.visit_cancel(bigint) to authenticated;
grant execute on function public.visit_remote(text, text, bigint, jsonb, text, text) to authenticated;
grant execute on function public.visit_history(text, bigint, bigint) to authenticated;
grant execute on function public.prospect_link(bigint, text) to authenticated;
grant execute on function public.prospect_list() to authenticated;
grant execute on function public.set_visit_types(text[]) to authenticated;
revoke insert, update, delete on public.visits, public.prospects, public.visit_types from anon, authenticated;
grant select on public.visits, public.prospects, public.visit_types to authenticated;
