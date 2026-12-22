-- Daftar toko per kelompok umur piutang (klik baris 1-30 hari dst di kotak Piutang jatuh tempo).
-- Aturan sama dengan ar_overdue: hanya faktur lewat jatuh tempo, Blacklist tidak dihitung, sales hanya tokonya sendiri.
-- p_bk: 1 = 1-30 hari, 2 = 31-60, 3 = 61-90, 4 = 91-120, 5 = lebih dari 120.
create or replace function public.ar_bucket(p_bk int) returns jsonb
language sql stable security definer set search_path = public as $$
  with mine as (
    select a.customer_id, c.customer_no, c.name, c.default_salesman sales, a.owing, (current_date - a.due_date) od
    from public.ar_open a join public.customers c on c.id = a.customer_id
    where auth.uid() is not null and a.owing > 0 and a.due_date < current_date
      and coalesce(c.default_salesman, '') <> 'Blacklist'
      and (my_role() in ('admin', 'manager') or c.default_salesman = any (my_salesmen()))),
  sel as (
    select customer_id, customer_no, name, sales, max(od) days, round(sum(owing)) owing, count(*) inv
    from mine
    where case when od <= 30 then 1 when od <= 60 then 2 when od <= 90 then 3 when od <= 120 then 4 else 5 end = p_bk
    group by customer_id, customer_no, name, sales)
  select coalesce(jsonb_agg(jsonb_build_object('no', customer_no, 'name', name, 'sales', sales, 'days', days, 'owing', owing, 'inv', inv)
                            order by days desc, owing desc), '[]'::jsonb) from sel
$$;
revoke all on function public.ar_bucket(int) from public, anon;
grant execute on function public.ar_bucket(int) to authenticated;
