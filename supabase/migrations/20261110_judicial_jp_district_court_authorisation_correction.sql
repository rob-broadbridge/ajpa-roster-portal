-- Correct District Court slot visibility and Judicial JP downgrade guards.
begin;

create or replace function public.is_district_court_slot(p_slot_id uuid)
returns boolean language sql stable security definer
set search_path = public
set row_security = off
as $$
  select exists (
    select 1 from public.duty_slots slot
    join public.service_desks desk on desk.id = slot.desk_id
    where slot.id = p_slot_id and coalesce(desk.is_district_court, false)
  );
$$;
revoke all on function public.is_district_court_slot(uuid) from public, anon, authenticated;
grant execute on function public.is_district_court_slot(uuid) to authenticated, service_role;

drop policy if exists judicial_jp_duty_slot_visibility on public.duty_slots;
create policy judicial_jp_duty_slot_visibility on public.duty_slots
as restrictive for select to authenticated
using (not public.is_district_court_slot(id) or public.is_approved_registrar() or public.is_judicial_jp());

create or replace function public.prevent_judicial_jp_downgrade_with_district_court_commitments()
returns trigger language plpgsql security definer
set search_path = public
set row_security = off
as $$
begin
  if coalesce(old.is_judicial_jp, false) and not coalesce(new.is_judicial_jp, false) then
    if exists (
      select 1 from public.duty_assignments assignment
      join public.duty_slots slot on slot.id = assignment.slot_id
      join public.service_desks desk on desk.id = slot.desk_id
      where assignment.profile_id = old.id and coalesce(desk.is_district_court, false)
    ) then
      raise exception using errcode = '23514', message =
        'This member is booked for one or more District Court slots and must be deregistered before Judicial JP status can be removed.';
    end if;
    if exists (
      select 1 from public.service_desks desk
      where coalesce(desk.is_district_court, false)
        and (desk.primary_admin_id = old.id or desk.secondary_admin_id = old.id)
    ) then
      raise exception using errcode = '23514', message =
        'This member is assigned as a District Court Desk Administrator and must be removed or replaced before Judicial JP status can be removed.';
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists profiles_prevent_judicial_jp_downgrade on public.profiles;
create trigger profiles_prevent_judicial_jp_downgrade
before update of is_judicial_jp on public.profiles
for each row execute function public.prevent_judicial_jp_downgrade_with_district_court_commitments();

commit;
