-- dash() lambat untuk akun sales (±3 detik, kadang lewat batas 8 detik):
-- 'updated' = max(synced_at) dari sales_lines, dan RLS sales_lines menghitung
-- line_salesman() untuk ~96 ribu baris. Jam sinkron bukan data rahasia, jadi
-- dibaca lewat fungsi security definer + indeks, cukup satu baris.

create index if not exists sales_lines_synced_at_idx on public.sales_lines (synced_at);

create or replace function public.data_updated()
returns timestamptz
language sql stable security definer
set search_path = public
as $$ select max(synced_at) from public.sales_lines $$;

revoke all on function public.data_updated() from public, anon;
grant execute on function public.data_updated() to authenticated;

do $$
declare d text;
begin
  d := pg_get_functiondef('public.dash(integer,integer[],text[],text[],text[])'::regprocedure);
  if position('(select max(synced_at) from public.sales_lines)' in d) = 0 then
    raise exception 'dash() tidak sesuai dugaan, perubahan dibatalkan';
  end if;
  execute replace(d, '(select max(synced_at) from public.sales_lines)', 'public.data_updated()');
end $$;
