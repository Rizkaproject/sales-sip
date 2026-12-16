-- Laporan pencapaian (menu Pencapaian) + notifikasi HP jam 17.00 WIB. Diterapkan 16 Des 2026 setelah uji rollback (cocok dengan Excel sore).
-- Merek diambil dari kategori barang Accurate (item_summary.cat), jadi tidak perlu menunggu upload HPP.

-- 1) Kelompok merek dari kategori barang (sama dengan kolom di Excel target)
create or replace function public.brand_of(cat text) returns text
language sql immutable as $$
  select case
    when cat like 'FEDERAL%' then 'FED'
    when cat = 'DV' or cat like 'DV %' then 'DV'
    when cat = 'PARAGON' then 'PRG'
    when cat = 'SUPREME' then 'SPR'
    when cat in ('INJECTION M', 'KABEL INJECTION') then 'IM'   -- keduanya IM (keputusan admin 16 Des 2026)
    when cat = 'UTICON' then 'UT'
    when cat = 'LEGRAND' then 'Legrand'
    when cat = 'SCHNEIDER' then 'Schneider'
    when cat = 'SIMON' then 'Simon'
    when cat = 'BROCO' then 'Broco'
    else 'Lain' end
$$;

-- 1b) Porsi target per merek (%). salesman '*' = porsi default untuk semua yang tidak diatur khusus.
create table if not exists public.brand_targets (
  year int not null,
  salesman text not null,
  brand text not null,
  pct numeric not null check (pct >= 0 and pct <= 100),
  primary key (year, salesman, brand)
);
alter table public.brand_targets enable row level security;
create policy brand_targets_read on public.brand_targets for select to authenticated using (true);
create policy brand_targets_admin on public.brand_targets for all to authenticated
  using ((select my_role()) = 'admin') with check ((select my_role()) = 'admin');

-- Isi awal dari Excel target 2026 (JKT & SBY). Default 64/35/1 berlaku untuk semua nama lain.
insert into public.brand_targets (year, salesman, brand, pct) values
  (2026, '*', 'FED', 64), (2026, '*', 'DV', 35), (2026, '*', 'UT', 1),
  (2026, 'Ridwan Susilo', 'FED', 65), (2026, 'Ridwan Susilo', 'DV', 25), (2026, 'Ridwan Susilo', 'IM', 10),
  (2026, 'Hendra Lionel', 'FED', 5), (2026, 'Hendra Lionel', 'DV', 5), (2026, 'Hendra Lionel', 'PRG', 90),
  -- MR Listrik: Excel baru 49%, sisa 51% masuk FED (keputusan admin 16 Des 2026) → FED 81%
  (2026, 'MR Listrik', 'FED', 81), (2026, 'MR Listrik', 'DV', 10), (2026, 'MR Listrik', 'Schneider', 5), (2026, 'MR Listrik', 'Simon', 4)
on conflict (year, salesman, brand) do update set pct = excluded.pct;

-- 2) Inti perhitungan (tidak dibuka ke pengguna). p_names null = semua salesman.
-- bt = target bulan per merek = target bulan × porsi merek (porsi khusus salesman, kalau tidak ada pakai '*').
create or replace function private.achv_rows(p_year int, p_month int, p_names text[])
returns jsonb language sql stable security definer set search_path = public as $$
  with b as (
    select salesman, public.brand_of(cat) brand, sum(om) om
    from public.item_summary
    where year = p_year and month = p_month and (p_names is null or salesman = any (p_names))
    group by 1, 2
  ), y as (
    select salesman, sum(om) ytd, sum(om) filter (where month = p_month) mon
    from public.sales_summary
    where year = p_year and month <= p_month and (p_names is null or salesman = any (p_names))
    group by 1
  ), cab as (
    select distinct on (salesman) salesman, cabang
    from (select salesman, cabang, sum(om) om from public.sales_summary
          where year = p_year and (p_names is null or salesman = any (p_names)) group by 1, 2) z
    order by salesman, om desc
  ), d as (
    select public.line_salesman(customer_id, customer_salesman, salesman) salesman, sum(amount) om
    from public.sales_lines where trans_date = (now() at time zone 'Asia/Jakarta')::date
    group by 1
  ), pct as (
    select coalesce((select pct_target from public.month_rules where year = p_year and month = p_month), 0) / 100.0 p
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'salesman', y.salesman,
      'cabang', cab.cabang,
      'brand', (select coalesce(jsonb_object_agg(b.brand, round(b.om)), '{}') from b where b.salesman = y.salesman),
      'bt', (select coalesce(jsonb_object_agg(bt.brand, round(coalesce(t.target, 0) * pct.p * bt.pct / 100)), '{}')
             from public.brand_targets bt
             where bt.year = p_year and bt.salesman = case when exists (select 1 from public.brand_targets x
               where x.year = p_year and x.salesman = y.salesman) then y.salesman else '*' end),
      'mon', round(coalesce(y.mon, 0)),
      'ytd', round(y.ytd),
      'today', round(coalesce(d.om, 0)),
      't_mon', round(coalesce(t.target, 0) * pct.p),
      't_year', round(coalesce(t.target, 0))
    ) order by cab.cabang, y.mon desc nulls last), '[]')
  from y cross join pct
  left join cab on cab.salesman = y.salesman
  left join d on d.salesman = y.salesman
  left join public.targets t on t.year = p_year and t.salesman = y.salesman
  where (p_names is null or y.salesman = any (p_names))
    and (y.ytd <> 0 or coalesce(t.target, 0) > 0)
$$;
revoke all on function private.achv_rows(int, int, text[]) from public, anon, authenticated;

-- 3) Untuk halaman Pencapaian: admin/manager lihat semua, sales/supervisor hanya namanya sendiri
create or replace function public.achievement(p_year int, p_month int)
returns jsonb language sql stable security definer set search_path = public as $$
  select private.achv_rows(p_year, p_month,
    case when my_role() in ('admin', 'manager') then null else my_salesmen() end)
$$;
revoke all on function public.achievement(int, int) from public, anon;
grant execute on function public.achievement(int, int) to authenticated;

-- 4) Langganan notifikasi per HP (satu akun bisa beberapa HP)
create table if not exists public.push_subs (
  id bigint generated always as identity primary key,
  user_id uuid not null references auth.users (id) on delete cascade,
  endpoint text not null unique,
  p256dh text not null,
  auth text not null,
  device text,
  created_at timestamptz not null default now(),
  last_ok timestamptz
);
alter table public.push_subs enable row level security;
create policy push_subs_own on public.push_subs for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

-- 5) Isi notifikasi per HP (dibaca edge function daily-push dengan service role)
-- Format angka Indonesia: 1.234,5
create or replace function private.fmt_id(v numeric, fmt text) returns text
language sql immutable as $$
  select translate(to_char(v, fmt), ',.', '.,')
$$;
create or replace function public.push_payloads()
returns table (id bigint, endpoint text, p256dh text, auth text, title text, body text)
language plpgsql stable security definer set search_path = public as $$
declare
  y int := extract(year from now() at time zone 'Asia/Jakarta');
  m int := extract(month from now() at time zone 'Asia/Jakarta');
  bln text := (array['Jan','Feb','Mar','Apr','Mei','Jun','Jul','Agu','Sep','Okt','Nov','Des'])[m];
  tgl text := to_char(now() at time zone 'Asia/Jakarta', 'FMDD') || ' ' || bln;
  r record; a jsonb; td numeric; mo numeric; tm numeric; yt numeric; ty numeric;
begin
  for r in
    select s.id sid, s.endpoint sep, s.p256dh sp, s.auth sa, p.role, p.salesman
    from public.push_subs s join public.profiles p on p.id = s.user_id
  loop
    a := private.achv_rows(y, m, case when r.role in ('admin', 'manager') then null
      else array(select btrim(x) from unnest(string_to_array(r.salesman, ';')) x where btrim(x) <> '') end);
    select coalesce(sum((e->>'today')::numeric), 0), coalesce(sum((e->>'mon')::numeric), 0),
           coalesce(sum((e->>'t_mon')::numeric), 0), coalesce(sum((e->>'ytd')::numeric), 0),
           coalesce(sum((e->>'t_year')::numeric), 0)
      into td, mo, tm, yt, ty from jsonb_array_elements(a) e;
    id := r.sid; endpoint := r.sep; p256dh := r.sp; auth := r.sa;
    title := 'Pencapaian ' || tgl || case when r.role in ('admin', 'manager') then ' · CV SIP' else '' end;
    body := 'Hari ini Rp ' || private.fmt_id(td / 1e6, 'FM999G990D0') || ' jt · ' || bln || ' Rp '
      || private.fmt_id(mo / 1e6, 'FM999G999G990') || ' jt'
      || case when tm > 0 then ' (' || private.fmt_id(mo / tm * 100, 'FM990D0') || '% target)' else '' end
      || case when ty > 0 then ' · Tahun ' || private.fmt_id(yt / ty * 100, 'FM990D0') || '%' else '' end;
    return next;
  end loop;
end $$;
revoke all on function public.push_payloads() from public, anon, authenticated;
grant execute on function public.push_payloads() to service_role;

-- 6) Jadwal: tiap hari 10.00 UTC = 17.00 WIB (memakai x-cron-key seperti fungsi lain)
create or replace function private.call_push(dry boolean default false) returns bigint
language sql security definer set search_path to 'public', 'private', 'extensions' as $$
  select net.http_post(
    url := 'https://dnvfrvucvaqigcrfxlti.supabase.co/functions/v1/daily-push',
    headers := jsonb_build_object('Content-Type','application/json','x-cron-key',(select value from private.config where key='cron_key')),
    body := jsonb_build_object('dry', dry), timeout_milliseconds := 60000);
$$;
revoke all on function private.call_push(boolean) from public, anon, authenticated;

select cron.unschedule('daily-push') where exists (select 1 from cron.job where jobname = 'daily-push');
select cron.schedule('daily-push', '0 10 * * *', $$select private.call_push(false)$$);
