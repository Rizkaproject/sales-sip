-- Tanda "ada kabar baru" untuk pemberi masukan (22 Des 2026).
-- seen_status = status terakhir yang sudah dilihat pengirim. Beda dengan status sekarang => ada kabar baru.
alter table public.feedback add column if not exists seen_status text;
update public.feedback set seen_status = 'baru' where seen_status is null;  -- semua masukan lama dianggap baru dilihat saat berstatus "baru"

create or replace function public.feedback_seen() returns void
language sql security definer set search_path = public as $$
  update public.feedback set seen_status = status where user_id = auth.uid() and seen_status is distinct from status
$$;
revoke all on function public.feedback_seen() from public, anon;
grant execute on function public.feedback_seen() to authenticated;
