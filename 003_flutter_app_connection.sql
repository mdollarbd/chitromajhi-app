-- Chitromajhi Flutter app connection migration
-- Run in Supabase SQL Editor. Designed to preserve the existing bookings table.

-- Create/refresh a profile row after every Auth signup.
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.profiles (id, full_name, email, phone, role)
  values (
    new.id,
    coalesce(new.raw_user_meta_data ->> 'full_name', ''),
    new.email,
    coalesce(new.raw_user_meta_data ->> 'phone', ''),
    'customer'
  )
  on conflict (id) do update
    set email = excluded.email,
        full_name = case when public.profiles.full_name = '' then excluded.full_name else public.profiles.full_name end,
        phone = case when public.profiles.phone = '' then excluded.phone else public.profiles.phone end;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
after insert on auth.users
for each row execute function public.handle_new_user();

-- Backfill profiles for Auth users that existed before the trigger was installed.
insert into public.profiles (id, full_name, email, phone, role)
select
  u.id,
  coalesce(u.raw_user_meta_data ->> 'full_name', ''),
  u.email,
  coalesce(u.raw_user_meta_data ->> 'phone', ''),
  'customer'
from auth.users u
on conflict (id) do nothing;

-- Ensure app customer IDs are populated from the existing legacy column.
update public.bookings
set customer_id = customer_user_id
where customer_id is null and customer_user_id is not null;

-- Helper for owner-only RLS policies; SECURITY DEFINER avoids profiles RLS recursion.
create or replace function public.is_chitromajhi_owner()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.profiles p
    where p.id = auth.uid() and p.role = 'owner'
  );
$$;

grant execute on function public.is_chitromajhi_owner() to authenticated;

alter table public.profiles enable row level security;
alter table public.bookings enable row level security;

-- Owner can see all bookings. Customers remain limited by the existing own-booking policy.
drop policy if exists "bookings_owner_select_all" on public.bookings;
create policy "bookings_owner_select_all"
on public.bookings for select to authenticated
using (public.is_chitromajhi_owner());

-- Only owner can change booking status through the app.
drop policy if exists "bookings_owner_update_all" on public.bookings;
create policy "bookings_owner_update_all"
on public.bookings for update to authenticated
using (public.is_chitromajhi_owner())
with check (public.is_chitromajhi_owner());

grant select on public.profiles, public.bookings to authenticated;
grant update (status, updated_at) on public.bookings to authenticated;

-- IMPORTANT: after creating/signing into the owner's Auth account, run this separately
-- with that account's actual UUID from Authentication > Users:
-- update public.profiles set role = 'owner' where id = 'PASTE_OWNER_AUTH_USER_UUID';
