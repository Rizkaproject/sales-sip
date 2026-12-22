-- Masukan No 5 (22 Des 2026): "Atur jenis kunjungan" tidak bisa menyimpan.
-- Sebab: peran authenticator (dipakai web) memuat safeupdate, yang menolak
-- UPDATE tanpa WHERE. set_visit_types memakai "update ... set active = false" tanpa WHERE.
create or replace function public.set_visit_types(p_names text[])
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare i int;
begin
  if coalesce(my_role(), '') <> 'admin' then raise exception 'Khusus admin'; end if;
  if coalesce(array_length(p_names, 1), 0) = 0 then raise exception 'Minimal satu jenis kunjungan'; end if;
  update public.visit_types set active = false where active;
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
