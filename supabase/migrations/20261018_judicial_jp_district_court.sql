-- Judicial JP and District Court eligibility.
begin;

alter table public.profiles
  add column if not exists is_judicial_jp boolean not null default false;

alter table public.service_desks
  add column if not exists is_district_court boolean not null default false;

create or replace function public.validate_judicial_jp_profile()
returns trigger language plpgsql set search_path = public as $$
begin
  if coalesce(new.is_judicial_jp, false) and coalesce(new.is_provisional, false) then
    raise exception 'A Provisional JP cannot also be marked as a Judicial JP.';
  end if;
  return new;
end;
$$;

drop trigger if exists profiles_validate_judicial_jp on public.profiles;
create trigger profiles_validate_judicial_jp
before insert or update of is_judicial_jp, is_provisional on public.profiles
for each row execute function public.validate_judicial_jp_profile();

create or replace function public.is_judicial_jp(p_profile_id uuid default auth.uid())
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.profiles
    where id = p_profile_id
      and status = 'Approved'
      and is_judicial_jp
  );
$$;
revoke all on function public.is_judicial_jp(uuid) from public, anon, authenticated;
grant execute on function public.is_judicial_jp(uuid) to authenticated, service_role;

create or replace function public.update_member_profile_and_role(
  p_member_id uuid, p_full_name text, p_phone text, p_warrant_number text,
  p_is_provisional boolean, p_is_judicial_jp boolean,
  p_new_role public.app_role, p_expected_status public.account_status,
  p_expected_role public.app_role)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_result jsonb;
begin
  if coalesce(p_is_provisional, false) and coalesce(p_is_judicial_jp, false) then
    raise exception 'A Provisional JP cannot also be marked as a Judicial JP.';
  end if;
  v_result := public.update_member_profile_and_role(
    p_member_id, p_full_name, p_phone, p_warrant_number, p_is_provisional,
    p_new_role, p_expected_status, p_expected_role);
  update public.profiles set is_judicial_jp = coalesce(p_is_judicial_jp, false)
  where id = p_member_id;
  return v_result;
end;
$$;
revoke all on function public.update_member_profile_and_role(uuid,text,text,text,boolean,boolean,public.app_role,public.account_status,public.app_role) from public, anon;
grant execute on function public.update_member_profile_and_role(uuid,text,text,text,boolean,boolean,public.app_role,public.account_status,public.app_role) to authenticated, service_role;

create or replace function public.validate_district_court_administrators()
returns trigger language plpgsql set search_path = public as $$
begin
  if coalesce(new.is_district_court, false) then
    if new.primary_admin_id is not null and not public.is_judicial_jp(new.primary_admin_id) then
      raise exception 'District Court Desk Administrators must be approved Judicial JPs.';
    end if;
    if new.secondary_admin_id is not null and not public.is_judicial_jp(new.secondary_admin_id) then
      raise exception 'District Court Desk Administrators must be approved Judicial JPs.';
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists service_desks_validate_district_court_administrators on public.service_desks;
create trigger service_desks_validate_district_court_administrators
before insert or update of is_district_court, primary_admin_id, secondary_admin_id
on public.service_desks for each row
execute function public.validate_district_court_administrators();

-- Restrict ordinary table reads as well as UI-derived lists. Registrars retain
-- access to all desks; approved Judicial JPs retain ordinary and District Court
-- desk visibility. Existing permissive policies remain otherwise unchanged.
drop policy if exists judicial_jp_service_desk_visibility on public.service_desks;
create policy judicial_jp_service_desk_visibility on public.service_desks
as restrictive for select to authenticated
using (not coalesce(is_district_court, false) or public.is_approved_registrar() or public.is_judicial_jp());

drop policy if exists judicial_jp_duty_slot_visibility on public.duty_slots;
create policy judicial_jp_duty_slot_visibility on public.duty_slots
as restrictive for select to authenticated
using (
  not exists (
    select 1 from public.service_desks desk
    where desk.id = duty_slots.desk_id and coalesce(desk.is_district_court, false)
  )
  or public.is_approved_registrar()
  or public.is_judicial_jp()
);

-- This trigger covers direct inserts and every SECURITY DEFINER registration
-- route, while deliberately leaving existing assignments untouched when a JP
-- later loses Judicial JP status.
create or replace function public.prevent_ineligible_district_court_assignment()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if exists (
    select 1
    from public.duty_slots slot
    join public.service_desks desk on desk.id = slot.desk_id
    where slot.id = new.slot_id and coalesce(desk.is_district_court, false)
  ) and not public.is_judicial_jp(new.profile_id) then
    raise exception using errcode = '42501', message = 'Only an approved Judicial JP may register for a District Court desk.';
  end if;
  return new;
end;
$$;

drop trigger if exists duty_assignments_require_judicial_jp on public.duty_assignments;
create trigger duty_assignments_require_judicial_jp
before insert on public.duty_assignments for each row
execute function public.prevent_ineligible_district_court_assignment();

create or replace function public.skip_district_court_statistics_reminder()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if exists (
    select 1 from public.duty_slots slot
    join public.service_desks desk on desk.id = slot.desk_id
    where slot.id = new.slot_id and coalesce(desk.is_district_court, false)
  ) then
    return null;
  end if;
  return new;
end;
$$;
drop trigger if exists duty_statistics_reminders_exclude_district_court on public.duty_statistics_reminders;
create trigger duty_statistics_reminders_exclude_district_court
before insert on public.duty_statistics_reminders for each row
execute function public.skip_district_court_statistics_reminder();

-- New overloads preserve the existing function signatures while allowing the
-- Registrar UI to maintain the new field.
create or replace function public.create_service_desk_for_current_user(
  p_code text, p_name text, p_address text, p_region_id uuid,
  p_primary_admin_id uuid, p_secondary_admin_id uuid,
  p_site_contact_name text, p_site_contact_email text,
  p_contact_person text, p_notes text, p_is_district_court boolean)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_desk_id uuid;
begin
  v_desk_id := public.create_service_desk_for_current_user(
    p_code, p_name, p_address, p_region_id, p_primary_admin_id,
    p_secondary_admin_id, p_site_contact_name, p_site_contact_email,
    p_contact_person, p_notes);
  update public.service_desks set is_district_court = coalesce(p_is_district_court, false) where id = v_desk_id;
  return v_desk_id;
end;
$$;
revoke all on function public.create_service_desk_for_current_user(text,text,text,uuid,uuid,uuid,text,text,text,text,boolean) from public, anon;
grant execute on function public.create_service_desk_for_current_user(text,text,text,uuid,uuid,uuid,text,text,text,text,boolean) to authenticated, service_role;

create or replace function public.update_service_desk_with_administrators(
  p_desk_id uuid, p_code text, p_name text, p_address text, p_region_id uuid,
  p_primary_admin_id uuid, p_secondary_admin_id uuid,
  p_expected_primary_admin_id uuid, p_expected_secondary_admin_id uuid,
  p_site_contact_name text, p_site_contact_email text,
  p_contact_person text, p_notes text, p_is_district_court boolean)
returns public.service_desks language plpgsql security definer set search_path = public as $$
declare v_desk public.service_desks;
begin
  v_desk := public.update_service_desk_with_administrators(
    p_desk_id, p_code, p_name, p_address, p_region_id,
    p_primary_admin_id, p_secondary_admin_id,
    p_expected_primary_admin_id, p_expected_secondary_admin_id,
    p_site_contact_name, p_site_contact_email, p_contact_person, p_notes);
  update public.service_desks set is_district_court = coalesce(p_is_district_court, false)
  where id = p_desk_id returning * into v_desk;
  return v_desk;
end;
$$;
revoke all on function public.update_service_desk_with_administrators(uuid,text,text,text,uuid,uuid,uuid,uuid,uuid,text,text,text,text,boolean) from public, anon;
grant execute on function public.update_service_desk_with_administrators(uuid,text,text,text,uuid,uuid,uuid,uuid,uuid,text,text,text,text,boolean) to authenticated, service_role;

-- The directory exposes the flag only to Registrars, matching existing
-- privacy treatment of profile administration fields.
drop function if exists public.get_roster_member_directory_for_current_user();
create or replace function public.get_roster_member_directory_for_current_user()
returns table(id uuid, full_name text, warrant_number text, email text, phone text, role text, status text, is_provisional boolean, is_judicial_jp boolean, is_approved boolean, can_be_desk_admin boolean, reminder_frequency text, reminder_start_date date, reminder_weeks integer)
language sql stable security definer set search_path = public as $$
  with actor as (select public.is_approved_registrar() as is_registrar)
  select member.id, member.full_name, member.warrant_number,
    case when actor.is_registrar then member.email else null end,
    case when actor.is_registrar then member.phone else null end,
    case when actor.is_registrar then member.role::text else null end,
    case when actor.is_registrar then member.status::text else null end,
    case when actor.is_registrar then member.is_provisional else false end,
    case when actor.is_registrar then member.is_judicial_jp else false end,
    member.status = 'Approved',
    member.status = 'Approved' and member.role in ('Admin', 'Registrar'),
    case when actor.is_registrar then member.desk_admin_reminder_frequency else null end,
    case when actor.is_registrar then member.desk_admin_reminder_start_date else null end,
    case when actor.is_registrar then member.desk_admin_reminder_weeks else null end
  from public.profiles member cross join actor
  where public.is_approved_member()
    and (actor.is_registrar or member.status = 'Approved' or member.id = auth.uid())
  order by member.full_name;
$$;
revoke all on function public.get_roster_member_directory_for_current_user() from public, anon;
grant execute on function public.get_roster_member_directory_for_current_user() to authenticated, service_role;

commit;
