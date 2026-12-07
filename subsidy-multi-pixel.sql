begin;

alter table subsidy_internal.site_settings
  add column if not exists pixel_ids text[] not null default array[]::text[];

update subsidy_internal.site_settings
set pixel_ids = array[pixel_id]
where pixel_id <> '' and cardinality(pixel_ids) = 0;

create or replace function public.get_subsidy_site_settings()
returns jsonb
language sql
stable
security definer
set search_path = pg_catalog, pg_temp
as $$
  select jsonb_build_object(
    'line_url', line_url,
    'pixel_id', coalesce(pixel_ids[1], ''),
    'pixel_ids', pixel_ids
  )
  from subsidy_internal.site_settings
  where singleton;
$$;

revoke all on function public.get_subsidy_site_settings() from public, anon, authenticated;
grant execute on function public.get_subsidy_site_settings() to anon, authenticated;

create or replace function public.update_subsidy_site_settings_v2(p_line_url text, p_pixel_ids text[])
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  new_line_url text := regexp_replace(coalesce(p_line_url, ''), '^[[:space:]]+|[[:space:]]+$', '', 'g');
  new_pixel_ids text[];
  primary_pixel_id text;
begin
  if public.is_subsidy_admin() is not true then
    raise exception 'Subsidy administrator access required.' using errcode = '42501';
  end if;

  if new_line_url <> '' and (
    length(new_line_url) > 2048
    or position(chr(92) in new_line_url) > 0
    or new_line_url !~* '^https://(lin[.]ee|line[.]me|page[.]line[.]me|liff[.]line[.]me)([/?#][^[:space:][:cntrl:]]*)?$'
  ) then
    raise exception 'Enter a valid HTTPS LINE link.' using errcode = '22023';
  end if;

  if p_pixel_ids is null or array_ndims(p_pixel_ids) > 1 or cardinality(p_pixel_ids) > 32 then
    raise exception 'Enter a list of up to 32 Facebook Pixel IDs.' using errcode = '22023';
  end if;

  new_pixel_ids := array(
    select regexp_replace(input.id, '^[[:space:]]+|[[:space:]]+$', '', 'g')
    from unnest(p_pixel_ids) with ordinality as input(id, ordinal)
    order by input.ordinal
  );

  if exists (
    select 1 from unnest(new_pixel_ids) as input(id)
    where input.id is null or input.id !~ '^[0-9]{5,25}$'
  ) then
    raise exception 'Enter valid numeric Facebook Pixel IDs.' using errcode = '22023';
  end if;

  if exists (
    select 1 from unnest(new_pixel_ids) as input(id)
    group by input.id having count(*) > 1
  ) then
    raise exception 'Facebook Pixel IDs must be unique.' using errcode = '22023';
  end if;

  primary_pixel_id := coalesce(new_pixel_ids[1], '');

  insert into subsidy_internal.site_settings (singleton, line_url, pixel_id, pixel_ids)
  values (true, new_line_url, primary_pixel_id, new_pixel_ids)
  on conflict (singleton) do update
    set line_url = excluded.line_url, pixel_id = excluded.pixel_id, pixel_ids = excluded.pixel_ids;

  return jsonb_build_object('line_url', new_line_url, 'pixel_id', primary_pixel_id, 'pixel_ids', new_pixel_ids);
end;
$$;

revoke all on function public.update_subsidy_site_settings_v2(text, text[]) from public, anon, authenticated;
grant execute on function public.update_subsidy_site_settings_v2(text, text[]) to authenticated;

create or replace function public.update_subsidy_site_settings(p_line_url text, p_pixel_id text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  new_pixel_id text := regexp_replace(coalesce(p_pixel_id, ''), '^[[:space:]]+|[[:space:]]+$', '', 'g');
  current_pixel_ids text[];
  remaining_pixel_ids text[];
begin
  if public.is_subsidy_admin() is not true then
    raise exception 'Subsidy administrator access required.' using errcode = '42501';
  end if;

  select pixel_ids into current_pixel_ids
  from subsidy_internal.site_settings
  where singleton
  for update;

  -- Legacy clients edit the first ID; keep the other IDs in their original order.
  remaining_pixel_ids := coalesce(current_pixel_ids[2:cardinality(current_pixel_ids)], array[]::text[]);
  if new_pixel_id <> '' then
    remaining_pixel_ids := array_prepend(new_pixel_id, array_remove(remaining_pixel_ids, new_pixel_id));
  end if;

  return public.update_subsidy_site_settings_v2(p_line_url, remaining_pixel_ids) - 'pixel_ids';
end;
$$;

revoke all on function public.update_subsidy_site_settings(text, text) from public, anon, authenticated;
grant execute on function public.update_subsidy_site_settings(text, text) to authenticated;

notify pgrst, 'reload schema';
commit;
