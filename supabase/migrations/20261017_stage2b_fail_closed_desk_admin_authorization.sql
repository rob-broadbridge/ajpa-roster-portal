-- Stage 2B correction: fail closed when an administrator slot is NULL.
-- PostgreSQL boolean OR can yield NULL; an IF condition evaluating to NULL
-- does not enter its branch, so the prior authorization check could fall
-- through for an Admin when the nonmatching slot was NULL.
begin;

create or replace function public.update_service_desk_with_administrators(
  p_desk_id uuid, p_code text, p_name text, p_address text, p_region_id uuid,
  p_primary_admin_id uuid, p_secondary_admin_id uuid,
  p_expected_primary_admin_id uuid, p_expected_secondary_admin_id uuid,
  p_site_contact_name text default '', p_site_contact_email text default '',
  p_contact_person text default '', p_notes text default '')
returns public.service_desks
language plpgsql security definer set search_path = public as $$
declare
  actor public.profiles;
  desk public.service_desks;
  registrar boolean;
  assigned boolean;
begin
  select * into actor from public.profiles where id = auth.uid();
  if actor.id is null or actor.status <> 'Approved' then
    raise exception using errcode='42501', message='Only an approved account may maintain a Service Desk.';
  end if;

  select * into desk from public.service_desks where id=p_desk_id for update;
  if desk.id is null then raise exception 'Service Desk not found.'; end if;

  registrar := actor.role='Registrar';
  -- Authorize solely from persisted assignments, and make NULL mean denied.
  -- Proposed administrator IDs below must never establish authority for this call.
  assigned := coalesce(
    actor.role='Admin' and
      (desk.primary_admin_id=actor.id or desk.secondary_admin_id=actor.id),
    false
  );
  if not registrar and not assigned then
    raise exception using errcode='42501', message='You are not an assigned Admin for this Service Desk.';
  end if;

  if desk.primary_admin_id is distinct from p_expected_primary_admin_id
     or desk.secondary_admin_id is distinct from p_expected_secondary_admin_id then
    raise exception using errcode='40001', message='The Desk Administrator assignments have changed since you opened this desk. Please review the current assignments and try again.';
  end if;
  if p_primary_admin_id is not null and not exists(
    select 1 from profiles where id=p_primary_admin_id and status='Approved' and role='Admin'
  ) then raise exception 'The selected Primary Desk Admin must be an approved Admin.'; end if;
  if p_secondary_admin_id is not null and not exists(
    select 1 from profiles where id=p_secondary_admin_id and status='Approved' and role='Admin'
  ) then raise exception 'The selected Secondary Desk Admin must be an approved Admin.'; end if;
  if p_primary_admin_id is not null and p_primary_admin_id=p_secondary_admin_id then
    raise exception 'Primary and Secondary Desk Admins must be different people.';
  end if;
  if not registrar and p_primary_admin_id is null and p_secondary_admin_id is null then
    raise exception using errcode='42501', message='An Admin may remove themselves only when another Admin remains.';
  end if;
  if not exists(select 1 from regions where id=p_region_id) then raise exception 'Select a valid region.'; end if;

  update service_desks set code=upper(trim(p_code)), name=trim(p_name), address=trim(p_address), region_id=p_region_id,
    primary_admin_id=p_primary_admin_id, secondary_admin_id=p_secondary_admin_id,
    site_contact_name=coalesce(p_site_contact_name,''), site_contact_email=coalesce(p_site_contact_email,''),
    contact_person=coalesce(p_contact_person,''), notes=coalesce(p_notes,''), updated_at=now()
    where id=p_desk_id returning * into desk;
  return desk;
end;
$$;

revoke all on function public.update_service_desk_with_administrators(uuid,text,text,text,uuid,uuid,uuid,uuid,uuid,text,text,text,text) from public, anon;
grant execute on function public.update_service_desk_with_administrators(uuid,text,text,text,uuid,uuid,uuid,uuid,uuid,text,text,text,text) to authenticated, service_role;

commit;
