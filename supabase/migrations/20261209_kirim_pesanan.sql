-- Kirim pesanan web ke Accurate sebagai Pesanan Penjualan (penomoran "Order WEB SIP", akhiran /WEB).
-- Alur: order_save -> send_status 'antri' (kalau saklar order_auto_send nyala) -> pg_cron tiap menit memanggil
-- accurate-write job 'send' -> 'terkirim' (status pesanan jadi 'diproses' + nomor Accurate).
-- send_status:
--   antri       : siap dikirim
--   mengirim    : sedang dikirim (diklaim fungsi)
--   terkirim    : sudah jadi Pesanan Penjualan di Accurate
--   gagal       : ditolak Accurate (pasti tidak tersimpan) -> admin perbaiki lalu "Kirim ulang"
--   cek         : jawaban tidak jelas (bisa jadi sudah tersimpan) -> admin cek di Accurate dulu, jangan langsung kirim ulang
--   tunggu_toko : calon pelanggan belum punya nomor pelanggan Accurate
alter table public.sales_orders add column if not exists send_status text
  check (send_status in ('antri', 'mengirim', 'terkirim', 'gagal', 'cek', 'tunggu_toko'));
alter table public.sales_orders add column if not exists send_error text;
alter table public.sales_orders add column if not exists send_at timestamptz;
alter table public.sales_orders add column if not exists accurate_id bigint;
create index if not exists sales_orders_send on public.sales_orders (send_status) where send_status in ('antri', 'mengirim', 'tunggu_toko');

-- saklar kirim otomatis (mulai MATI; dinyalakan setelah pesanan uji dicek)
insert into public.settings (key, value) values ('order_auto_send', 'false'::jsonb) on conflict (key) do nothing;

-- pesanan baru langsung masuk antrian kalau saklar nyala
create or replace function private.sales_orders_queue() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if coalesce((select value = 'true'::jsonb from public.settings where key = 'order_auto_send'), false) then
    new.send_status := case when new.customer_no is not null then 'antri' else 'tunggu_toko' end;
  end if;
  return new;
end $$;
drop trigger if exists sales_orders_queue on public.sales_orders;
create trigger sales_orders_queue before insert on public.sales_orders
  for each row execute function private.sales_orders_queue();

-- Admin: kirim satu pesanan sekarang (juga untuk "Kirim ulang" setelah gagal / setelah dicek)
create or replace function public.order_send(p_id bigint)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare o public.sales_orders; v_no text;
begin
  if coalesce(my_role(), '') <> 'admin' then raise exception 'Hanya admin'; end if;
  select * into o from public.sales_orders where id = p_id for update;
  if o.id is null then raise exception 'Pesanan tidak ditemukan'; end if;
  if o.status <> 'baru' then raise exception 'Hanya pesanan berstatus Baru yang bisa dikirim'; end if;
  if o.send_status in ('mengirim', 'terkirim') then raise exception 'Pesanan ini sedang/sudah dikirim'; end if;
  v_no := coalesce(o.customer_no, (select customer_no from public.prospects where id = o.prospect_id));
  if v_no is null then raise exception 'Calon pelanggan ini belum dihubungkan ke pelanggan Accurate'; end if;
  update public.sales_orders set send_status = 'antri', send_error = null where id = p_id;
  insert into public.change_log (by_name, action)
  values ((select nama from public.profiles where id = auth.uid()), format('mengirim pesanan #%s (%s) ke Accurate', p_id, o.cust_name));
  return jsonb_build_object('ok', true);
end $function$;

-- Admin: nyalakan / matikan kirim otomatis
create or replace function public.order_auto_send_set(p_on boolean)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
begin
  if coalesce(my_role(), '') <> 'admin' then raise exception 'Hanya admin'; end if;
  insert into public.settings (key, value) values ('order_auto_send', to_jsonb(p_on))
    on conflict (key) do update set value = excluded.value;
  insert into public.change_log (by_name, action)
  values ((select nama from public.profiles where id = auth.uid()), case when p_on then 'menyalakan' else 'mematikan' end || ' kirim otomatis pesanan ke Accurate');
  return jsonb_build_object('ok', true, 'on', p_on);
end $function$;

-- Status pesanan: pesanan yang sedang/sudah dikirim tidak boleh dibatalkan atau diubah manual dari web
create or replace function public.order_set_status(p_id bigint, p_status text, p_accurate_no text default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare o public.sales_orders; r text := coalesce(my_role(), '');
begin
  select * into o from public.sales_orders where id = p_id;
  if o.id is null then raise exception 'Pesanan tidak ditemukan'; end if;
  if p_status not in ('baru', 'diproses', 'batal') then raise exception 'Status tidak dikenal'; end if;
  if r <> 'admin' and not (o.user_id = auth.uid() and o.status = 'baru' and p_status = 'batal') then
    raise exception 'Tidak punya akses';
  end if;
  if o.send_status in ('antri', 'mengirim', 'terkirim') then
    raise exception 'Pesanan ini sedang/sudah dikirim ke Accurate. Ubah atau batalkan langsung di Accurate.';
  end if;
  update public.sales_orders set status = p_status,
         accurate_no = case when p_status = 'diproses' then nullif(btrim(coalesce(p_accurate_no, '')), '') else accurate_no end,
         processed_at = case when p_status = 'baru' then null else now() end,
         processed_by = case when p_status = 'baru' then null else (select nama from public.profiles where id = auth.uid()) end,
         -- diproses manual / batal: keluar dari antrian kirim
         send_status = case when p_status = 'baru' then send_status else null end
   where id = p_id;
  insert into public.change_log (by_name, action)
  values ((select nama from public.profiles where id = auth.uid()), format('mengubah status pesanan #%s (%s) jadi %s', p_id, o.cust_name, p_status));
  return jsonb_build_object('ok', true);
end $function$;

revoke all on function public.order_send(bigint) from public, anon;
revoke all on function public.order_auto_send_set(boolean) from public, anon;
grant execute on function public.order_send(bigint) to authenticated;
grant execute on function public.order_auto_send_set(boolean) to authenticated;

-- pemanggil fungsi tulis (sama seperti call_sync)
create or replace function private.call_write(job text) returns bigint
language sql security definer set search_path to 'public', 'private', 'extensions' as $$
  select net.http_post(
    url := 'https://dnvfrvucvaqigcrfxlti.supabase.co/functions/v1/accurate-write',
    headers := jsonb_build_object('Content-Type','application/json','x-cron-key',(select value from private.config where key='cron_key')),
    body := jsonb_build_object('job', job), timeout_milliseconds := 120000);
$$;

-- tiap menit, hanya kalau ada yang perlu dikirim
select cron.unschedule('send-orders') where exists (select 1 from cron.job where jobname = 'send-orders');
select cron.schedule('send-orders', '* * * * *', $$select private.call_write('send') where exists (
  select 1 from public.sales_orders o where o.send_status in ('antri', 'mengirim')
     or (o.send_status = 'tunggu_toko' and exists (select 1 from public.prospects p where p.id = o.prospect_id and p.customer_no is not null)))$$);
