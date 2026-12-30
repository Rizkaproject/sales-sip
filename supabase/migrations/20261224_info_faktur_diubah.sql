-- Diterapkan 30 Des 2026. Info faktur yang diubah di Accurate.
create table if not exists public.invoice_changes (
  id bigint generated always as identity primary key,
  invoice_id bigint not null, number text, trans_date date, changed_at text,
  old_amount numeric, new_amount numeric, detected_at timestamptz not null default now()
);
alter table public.invoice_changes enable row level security;
create policy "admin baca perubahan faktur" on public.invoice_changes for select to authenticated using (my_role() = 'admin');

-- jumlah faktur yang sedang ditarik ulang (hanya angka), untuk kotak info di Beranda
create or replace function public.resync_info() returns integer
language sql stable security definer set search_path = public as $$
  select case when coalesce(my_role(), '') = '' then 0
    else (select count(*)::int from public.invoice_queue where status = 'pending' and done_at is not null) end
$$;
revoke all on function public.resync_info() from public, anon;
grant execute on function public.resync_info() to authenticated;
