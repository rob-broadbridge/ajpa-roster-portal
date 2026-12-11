-- Stage 3D follow-up: restrict direct execution of the internal withdrawal trigger.
-- The function is invoked by PostgreSQL through its trigger, not by client RPCs.
-- Hosted ownership, default privileges and hosted ACL state remain unverified.

revoke execute on function public.record_recurring_withdrawal_override() from public;
revoke execute on function public.record_recurring_withdrawal_override() from anon;
revoke execute on function public.record_recurring_withdrawal_override() from authenticated;
revoke execute on function public.record_recurring_withdrawal_override() from service_role;
