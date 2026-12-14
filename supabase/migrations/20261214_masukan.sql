-- Masukan / permintaan perubahan dashboard dari pengguna (tombol "Masukan" di semua halaman).
-- Alur: baru -> disetujui / ditolak (admin) -> dikerjakan -> selesai.
-- Yang disetujui dikerjakan oleh Claude (dibaca langsung dari tabel ini) setelah admin minta.
create table if not exists public.feedback (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  user_id uuid default auth.uid() references auth.users (id) on delete set null,
  user_name text,
  user_role text,
  kind text not null check (kind in ('ide', 'salah', 'angka', 'lain')),
  page text,
  body text not null check (length(btrim(body)) between 5 and 2000),
  status text not null default 'baru' check (status in ('baru', 'disetujui', 'ditolak', 'dikerjakan', 'selesai')),
  admin_note text,
  decided_at timestamptz,
  decided_by text,
  done_at timestamptz
);
create index if not exists feedback_status on public.feedback (status, created_at desc);
alter table public.feedback enable row level security;
revoke all on public.feedback from anon, authenticated;
grant select on public.feedback to authenticated;
-- pengguna melihat masukannya sendiri; admin melihat semua
drop policy if exists "baca masukan" on public.feedback;
create policy "baca masukan" on public.feedback for select to authenticated
  using (user_id = (select auth.uid()) or (select my_role()) = 'admin');

-- kirim masukan (nama & role diisi dari profil, bukan dari browser)
create or replace function public.feedback_send(p_kind text, p_page text, p_body text)
returns bigint language plpgsql security definer set search_path = public as $$
declare me public.profiles; v_id bigint;
begin
  select * into me from public.profiles where id = auth.uid();
  if me.id is null then raise exception 'Belum login'; end if;
  if length(btrim(coalesce(p_body, ''))) < 5 then raise exception 'Tulis masukan minimal 5 huruf'; end if;
  if (select count(*) from public.feedback where user_id = me.id and created_at > now() - interval '1 day') >= 20 then
    raise exception 'Sudah 20 masukan hari ini. Coba lagi besok.';
  end if;
  insert into public.feedback (user_id, user_name, user_role, kind, page, body)
  values (me.id, me.nama, me.role, coalesce(nullif(p_kind, ''), 'lain'), left(p_page, 60), left(btrim(p_body), 2000))
  returning id into v_id;
  return v_id;
end $$;
revoke all on function public.feedback_send(text, text, text) from public, anon;
grant execute on function public.feedback_send(text, text, text) to authenticated;

-- admin: setujui / tolak / tandai dikerjakan / selesai, dengan catatan
create or replace function public.feedback_decide(p_id bigint, p_status text, p_note text default null)
returns void language plpgsql security definer set search_path = public as $$
declare me public.profiles;
begin
  select * into me from public.profiles where id = auth.uid();
  if coalesce(me.role, '') <> 'admin' then raise exception 'Hanya admin'; end if;
  if p_status not in ('baru', 'disetujui', 'ditolak', 'dikerjakan', 'selesai') then raise exception 'Status tidak dikenal'; end if;
  update public.feedback set status = p_status,
    admin_note = coalesce(nullif(btrim(coalesce(p_note, '')), ''), admin_note),
    decided_at = case when p_status in ('disetujui', 'ditolak') then now() else decided_at end,
    decided_by = case when p_status in ('disetujui', 'ditolak') then me.nama else decided_by end,
    done_at = case when p_status = 'selesai' then now() else null end
  where id = p_id;
  if not found then raise exception 'Masukan tidak ditemukan'; end if;
end $$;
revoke all on function public.feedback_decide(bigint, text, text) from public, anon;
grant execute on function public.feedback_decide(bigint, text, text) to authenticated;
