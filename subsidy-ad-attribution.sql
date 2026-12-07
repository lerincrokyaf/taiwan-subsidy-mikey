begin;

alter table public.subsidy_applications
  add column if not exists fb_ad_id text
  check (fb_ad_id collate "C" ~ '^[0-9]{5,25}$');

create or replace function public.submit_subsidy_application(payload jsonb)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  application_id uuid;
  applicant_age integer;
  facebook_ad_id text;
begin
  if jsonb_typeof(payload) is distinct from 'object'
    or octet_length(payload::text) > 65536 then
    raise exception 'Invalid application payload.' using errcode = '22023';
  end if;

  if exists (
    select 1
    from unnest(array[
      'apply_type', 'apply_amount', 'name', 'residence', 'line_id',
      'phone', 'id_number', 'warning_account'
    ]) as required(field)
    where jsonb_typeof(payload -> required.field) is distinct from 'string'
      or not (payload ->> required.field ~ '[^[:space:]]')
  ) or jsonb_typeof(payload -> 'age') is distinct from 'number'
    or not (payload ->> 'age' ~ '^[0-9]{2,3}$') then
    raise exception 'Invalid application fields.' using errcode = '22023';
  end if;

  if payload ->> 'warning_account' <> 'no' then
    raise exception 'The application cannot be submitted for a warning account.'
      using errcode = '22023';
  end if;

  if payload ? 'request_id' and
    jsonb_typeof(payload -> 'request_id') is distinct from 'string' then
    raise exception 'Invalid application request ID.' using errcode = '22023';
  end if;

  application_id := coalesce((payload ->> 'request_id')::uuid, gen_random_uuid());
  applicant_age := (payload ->> 'age')::integer;

  if jsonb_typeof(payload -> 'fb_ad_id') = 'string' then
    facebook_ad_id := regexp_replace(payload ->> 'fb_ad_id', '^[[:space:]]+|[[:space:]]+$', '', 'g');
    if facebook_ad_id collate "C" !~ '^[0-9]{5,25}$' then
      facebook_ad_id := null;
    end if;
  end if;

  insert into public.subsidy_applications (
    id, apply_type, apply_amount, name, age, residence, line_id, phone, id_number,
    warning_account, fb_ad_id
  ) values (
    application_id, payload ->> 'apply_type', payload ->> 'apply_amount', payload ->> 'name',
    applicant_age, payload ->> 'residence', payload ->> 'line_id', payload ->> 'phone',
    payload ->> 'id_number', payload ->> 'warning_account', facebook_ad_id
  )
  on conflict (id) do nothing;

  if not found and not exists (
    select 1
    from public.subsidy_applications as existing
    where existing.id = application_id
      and existing.apply_type = payload ->> 'apply_type'
      and existing.apply_amount = payload ->> 'apply_amount'
      and existing.name = payload ->> 'name'
      and existing.age = applicant_age
      and existing.residence = payload ->> 'residence'
      and existing.line_id = payload ->> 'line_id'
      and existing.phone = payload ->> 'phone'
      and existing.id_number = payload ->> 'id_number'
      and existing.warning_account = payload ->> 'warning_account'
      and existing.fb_ad_id is not distinct from facebook_ad_id
  ) then
    raise exception 'This application request ID cannot be used.'
      using errcode = '23505';
  end if;

  return application_id;
end;
$$;

notify pgrst, 'reload schema';
commit;
