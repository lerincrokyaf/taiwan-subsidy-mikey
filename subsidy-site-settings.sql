begin;

create table if not exists subsidy_internal.site_settings (
  singleton boolean primary key default true check (singleton),
  line_url text not null default '',
  pixel_id text not null default ''
);

alter table subsidy_internal.site_settings enable row level security;
revoke all on table subsidy_internal.site_settings from public, anon, authenticated;

insert into subsidy_internal.site_settings (singleton) values (true)
on conflict (singleton) do nothing;

create or replace function public.get_subsidy_site_settings()
returns jsonb
language sql
stable
security definer
set search_path = pg_catalog, pg_temp
as $$
  select jsonb_build_object('line_url', line_url, 'pixel_id', pixel_id)
  from subsidy_internal.site_settings
  where singleton;
$$;

revoke all on function public.get_subsidy_site_settings() from public, anon, authenticated;
grant execute on function public.get_subsidy_site_settings() to anon, authenticated;

create or replace function public.update_subsidy_site_settings(p_line_url text, p_pixel_id text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  new_line_url text := regexp_replace(coalesce(p_line_url, ''), '^[[:space:]]+|[[:space:]]+$', '', 'g');
  new_pixel_id text := regexp_replace(coalesce(p_pixel_id, ''), '^[[:space:]]+|[[:space:]]+$', '', 'g');
begin
  if not public.is_subsidy_admin() then
    raise exception 'Subsidy administrator access required.' using errcode = '42501';
  end if;

  if new_line_url <> '' and (
    length(new_line_url) > 2048
    or position(chr(92) in new_line_url) > 0
    or new_line_url !~* '^https://(lin[.]ee|line[.]me|page[.]line[.]me|liff[.]line[.]me)([/?#][^[:space:][:cntrl:]]*)?$'
  ) then
    raise exception 'Enter a valid HTTPS LINE link.' using errcode = '22023';
  end if;

  if new_pixel_id <> '' and new_pixel_id !~ '^[0-9]{5,25}$' then
    raise exception 'Enter a valid numeric Facebook Pixel ID.' using errcode = '22023';
  end if;

  insert into subsidy_internal.site_settings (singleton, line_url, pixel_id)
  values (true, new_line_url, new_pixel_id)
  on conflict (singleton) do update
    set line_url = excluded.line_url, pixel_id = excluded.pixel_id;

  return jsonb_build_object('line_url', new_line_url, 'pixel_id', new_pixel_id);
end;
$$;

revoke all on function public.update_subsidy_site_settings(text, text) from public, anon, authenticated;
grant execute on function public.update_subsidy_site_settings(text, text) to authenticated;

notify pgrst, 'reload schema';
commit;
