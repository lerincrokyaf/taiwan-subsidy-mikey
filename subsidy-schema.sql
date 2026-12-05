begin;

create schema if not exists subsidy_internal;
revoke all on schema subsidy_internal from public, anon, authenticated;

create table if not exists subsidy_internal.admins (
  user_id uuid primary key references auth.users (id) on delete cascade
);

alter table subsidy_internal.admins enable row level security;
revoke all on table subsidy_internal.admins from public, anon, authenticated;

create table if not exists public.subsidy_applications (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  apply_type text not null check (apply_type in (
    '失業補助', '就業補助', '國民年金', '低收入戶家庭補助', '育嬰留職停薪津貼'
  )),
  apply_amount text not null check (apply_amount in (
    '10萬 - 20萬', '20萬 - 30萬', '30萬 - 50萬', '50萬 - 100萬'
  )),
  name text not null check (name ~ '[^[:space:]]'),
  age integer not null check (age between 18 and 100),
  residence text not null check (residence in (
    '台北市', '新北市', '桃園市', '台中市', '台南市', '高雄市', '基隆市', '新竹市',
    '新竹縣', '苗栗縣', '彰化縣', '南投縣', '雲林縣', '嘉義市', '嘉義縣', '屏東縣',
    '宜蘭縣', '花蓮縣', '台東縣', '澎湖縣', '金門縣', '連江縣'
  )),
  line_id text not null check (line_id ~ '[^[:space:]]'),
  phone text not null check (phone ~ '[^[:space:]]'),
  id_number text not null check (id_number ~ '[^[:space:]]'),
  warning_account text not null check (warning_account = 'no'),
  status text not null default 'new' check (status in (
    'new', 'contacted', 'processing', 'approved', 'rejected', 'invalid'
  )),
  note text not null default ''
);

create index if not exists subsidy_applications_created_at_idx
  on public.subsidy_applications (created_at desc, id desc);

alter table public.subsidy_applications enable row level security;
revoke all on table public.subsidy_applications from public, anon, authenticated;
grant select, update (status, note) on public.subsidy_applications to authenticated;

create or replace function public.is_subsidy_admin()
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, pg_temp
as $$
  select exists (
    select 1
    from subsidy_internal.admins
    where user_id = auth.uid()
  );
$$;

revoke all on function public.is_subsidy_admin() from public, anon, authenticated;
grant execute on function public.is_subsidy_admin() to authenticated;

drop policy if exists subsidy_admin_select on public.subsidy_applications;
create policy subsidy_admin_select
on public.subsidy_applications for select to authenticated
using ((select public.is_subsidy_admin()));

drop policy if exists subsidy_admin_update on public.subsidy_applications;
create policy subsidy_admin_update
on public.subsidy_applications for update to authenticated
using ((select public.is_subsidy_admin()))
with check ((select public.is_subsidy_admin()));

create or replace function public.submit_subsidy_application(payload jsonb)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  application_id uuid;
  applicant_age integer;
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

  insert into public.subsidy_applications (
    id, apply_type, apply_amount, name, age, residence, line_id, phone, id_number,
    warning_account
  ) values (
    application_id, payload ->> 'apply_type', payload ->> 'apply_amount', payload ->> 'name',
    applicant_age, payload ->> 'residence', payload ->> 'line_id', payload ->> 'phone',
    payload ->> 'id_number', payload ->> 'warning_account'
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
  ) then
    raise exception 'This application request ID cannot be used.'
      using errcode = '23505';
  end if;

  return application_id;
end;
$$;

revoke all on function public.submit_subsidy_application(jsonb) from public, anon, authenticated;
grant execute on function public.submit_subsidy_application(jsonb) to anon, authenticated;

notify pgrst, 'reload schema';
commit;
