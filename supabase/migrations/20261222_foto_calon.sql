-- Foto calon pelanggan (masukan No 4, 22 Des 2026)
-- Aturan (diputuskan admin): maks 2 foto per calon pelanggan; dihapus otomatis 60 hari sejak foto diambil;
-- kalau calon pelanggan sudah dihubungkan ke Accurate, fotonya tidak diperlukan lagi (disembunyikan, lalu dihapus malam itu juga).
-- Tempat simpan: bucket PRIVAT 'prospect-photos', path "<id calon pelanggan>/<acak>.jpg".

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('prospect-photos', 'prospect-photos', false, 1048576, array['image/jpeg'])
on conflict (id) do update set public = false, file_size_limit = 1048576, allowed_mime_types = array['image/jpeg'];

create table if not exists public.prospect_photos (
  id bigint generated always as identity primary key,
  prospect_id bigint not null references public.prospects(id) on delete cascade,
  path text not null unique,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);
create index if not exists prospect_photos_prospect_idx on public.prospect_photos (prospect_id);
alter table public.prospect_photos enable row level security;  -- tanpa policy: hanya lewat fungsi di bawah
revoke all on public.prospect_photos from anon, authenticated;

-- boleh mengelola foto? admin/manager, pembuat, atau salesman akunnya; hanya selama BELUM dihubungkan ke Accurate
create or replace function public.prospect_photo_ok(p_id bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.prospects p
    where p.id = p_id and p.customer_no is null
      and (coalesce(my_role(), '') in ('admin', 'manager') or p.created_by = auth.uid() or p.salesman = any (my_salesmen())))
$$;
revoke all on function public.prospect_photo_ok(bigint) from public, anon;
grant execute on function public.prospect_photo_ok(bigint) to authenticated;

-- izin file di storage (maks 2 file per folder calon pelanggan)
drop policy if exists "foto calon lihat" on storage.objects;
drop policy if exists "foto calon unggah" on storage.objects;
drop policy if exists "foto calon hapus" on storage.objects;
create policy "foto calon lihat" on storage.objects for select to authenticated
  using (bucket_id = 'prospect-photos' and case when (storage.foldername(name))[1] ~ '^[0-9]{1,15}$'
         then public.prospect_photo_ok(((storage.foldername(name))[1])::bigint) else false end);
create policy "foto calon hapus" on storage.objects for delete to authenticated
  using (bucket_id = 'prospect-photos' and case when (storage.foldername(name))[1] ~ '^[0-9]{1,15}$'
         then public.prospect_photo_ok(((storage.foldername(name))[1])::bigint) else false end);
create policy "foto calon unggah" on storage.objects for insert to authenticated
  with check (bucket_id = 'prospect-photos' and case when (storage.foldername(name))[1] ~ '^[0-9]{1,15}$'
         then public.prospect_photo_ok(((storage.foldername(name))[1])::bigint)
              and (select count(*) from storage.objects o where o.bucket_id = 'prospect-photos'
                     and (storage.foldername(o.name))[1] = (storage.foldername(name))[1]) < 2
         else false end);

-- daftar foto satu calon pelanggan (kosong kalau sudah dihubungkan ke Accurate)
create or replace function public.prospect_photos(p_id bigint) returns jsonb
language sql stable security definer set search_path = public as $$
  select case when public.prospect_photo_ok(p_id)
    then coalesce((select jsonb_agg(jsonb_build_object('id', f.id, 'path', f.path, 'created_at', f.created_at) order by f.id)
                   from public.prospect_photos f where f.prospect_id = p_id), '[]'::jsonb)
    else '[]'::jsonb end
$$;

-- catat foto yang sudah diunggah
create or replace function public.prospect_photo_add(p_id bigint, p_path text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_id bigint;
begin
  if not public.prospect_photo_ok(p_id) then raise exception 'Tidak bisa menambah foto untuk calon pelanggan ini'; end if;
  if p_path is null or p_path !~ ('^' || p_id::text || '/[A-Za-z0-9-]{8,64}\.jpg$') then raise exception 'Alamat foto tidak valid'; end if;
  if (select count(*) from public.prospect_photos where prospect_id = p_id) >= 2 then raise exception 'Maksimal 2 foto'; end if;
  insert into public.prospect_photos (prospect_id, path) values (p_id, p_path) returning id into v_id;
  return jsonb_build_object('id', v_id);
end $$;

-- hapus satu foto: baris dihapus di sini, filenya dihapus oleh aplikasi (atau pembersihan malam)
create or replace function public.prospect_photo_del(p_photo bigint) returns text
language plpgsql security definer set search_path = public as $$
declare f public.prospect_photos;
begin
  select * into f from public.prospect_photos where id = p_photo;
  if f.id is null then return null; end if;
  if not public.prospect_photo_ok(f.prospect_id) then raise exception 'Tidak punya akses'; end if;
  delete from public.prospect_photos where id = p_photo;
  return f.path;
end $$;

revoke all on function public.prospect_photos(bigint), public.prospect_photo_add(bigint, text), public.prospect_photo_del(bigint) from public, anon;
grant execute on function public.prospect_photos(bigint), public.prospect_photo_add(bigint, text), public.prospect_photo_del(bigint) to authenticated;

-- untuk pembersihan malam (hanya service role / edge function)
-- file yang harus dihapus: lebih dari 60 hari, ATAU calon pelanggannya sudah dihubungkan ke Accurate, ATAU calon pelanggannya sudah tidak ada
create or replace function public.photo_expired() returns text[]
language sql stable security definer set search_path = public, storage as $$
  select coalesce(array_agg(o.name), '{}') from storage.objects o
  where o.bucket_id = 'prospect-photos'
    and (o.created_at < now() - interval '60 days'
         or not exists (select 1 from public.prospects p
                         where (storage.foldername(o.name))[1] ~ '^[0-9]{1,15}$'
                           and p.id = ((storage.foldername(o.name))[1])::bigint and p.customer_no is null))
$$;
create or replace function public.photo_rows_drop(p_names text[]) returns integer
language sql security definer set search_path = public as $$
  with d as (delete from public.prospect_photos where path = any (p_names) returning 1) select count(*)::int from d
$$;
revoke all on function public.photo_expired(), public.photo_rows_drop(text[]) from public, anon, authenticated;
grant execute on function public.photo_expired(), public.photo_rows_drop(text[]) to service_role;

-- jadwal: tiap malam 03.00 WIB (20.00 UTC)
create or replace function private.call_photo_cleanup() returns bigint
language sql security definer set search_path to 'public', 'private', 'extensions' as $$
  select net.http_post(
    url := 'https://dnvfrvucvaqigcrfxlti.supabase.co/functions/v1/photo-cleanup',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-cron-key', (select value from private.config where key = 'cron_key')),
    body := '{}'::jsonb, timeout_milliseconds := 60000);
$$;
select cron.schedule('photo-cleanup', '0 20 * * *', 'select private.call_photo_cleanup()');
