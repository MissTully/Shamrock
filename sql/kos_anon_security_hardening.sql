-- NOT APPLIED — awaiting Melissa's approval
--
-- Krewe of Shamrock: anon SECURITY DEFINER hardening
-- Source: Doug's platform health and credential audit reports.
-- Drafted from a read-only inventory of Supabase project oazwkwflgbthojvnclfc
-- on Dec 18, 2026. Nothing in this file has been run against the database.
--
-- What it does:
--   1. Switches public.v_badge_leaderboard to security_invoker = true.
--      This is the only ERROR lint in the Supabase security advisor.
--      Columns, order and types stay the same.
--   2. Revokes EXECUTE from anon and PUBLIC on the 18 SECURITY DEFINER
--      functions that anon can call today but that no public page uses
--      (8 trigger functions and 10 access-control helpers).
--      Each of the 18 already grants EXECUTE explicitly to authenticated
--      and service_role, so the Member Hub, RLS checks and server jobs
--      keep working after anon and PUBLIC lose access.
--
-- After this runs, anon keeps EXECUTE only on the 17 intended public entry
-- points: list_public_donation_form, list_public_parade_guest_events,
-- list_public_shop_checkout, list_public_shop_products,
-- list_public_shop_vendor_looks, list_public_shop_vendors,
-- register_parade_guest, rsvp_to_event, submit_membership_application,
-- submit_membership_full_application, submit_volunteer_inquiry,
-- buy_5050_public, enter_basket_public, resolve_qr, hub_door_status,
-- volunteer_slot_summary, lookup_membership_full_application.
--
-- Idempotent: safe to run more than once.

begin;

-- 1. Badge leaderboard view: run as the caller, not the view owner.
--    The view reads kos_internal.badge_leaderboard_rows(), a SECURITY DEFINER
--    function that only authenticated can execute. Signed-in members keep
--    access. anon has no grant on the view today and still will not.
alter view public.v_badge_leaderboard set (security_invoker = true);

-- Keep the server role working with the view once it runs as the caller.
-- service_role can already select the view; this lets it run the underlying
-- function too. anon is not granted anything here.
grant execute on function kos_internal.badge_leaderboard_rows() to service_role;

revoke all on public.v_badge_leaderboard from anon;
grant select on public.v_badge_leaderboard to authenticated;

-- 2a. Trigger functions. Trigger functions do not need EXECUTE for anon or
--     signed-in users; triggers fire regardless of the caller's EXECUTE grant.
revoke execute on function public.kos_access_member_status_trg() from anon, public;
revoke execute on function public.kos_badges_from_checkin() from anon, public;
revoke execute on function public.kos_badges_from_signup() from anon, public;
revoke execute on function public.kos_badges_from_volunteer_hours() from anon, public;
revoke execute on function public.kos_badges_parade_ready_trg() from anon, public;
revoke execute on function public.kos_payments_classify_shop() from anon, public;
revoke execute on function public.kos_payments_match_parade_guest() from anon, public;
revoke execute on function public.kos_payments_shop_order_emails() from anon, public;

grant execute on function public.kos_access_member_status_trg() to authenticated, service_role;
grant execute on function public.kos_badges_from_checkin() to authenticated, service_role;
grant execute on function public.kos_badges_from_signup() to authenticated, service_role;
grant execute on function public.kos_badges_from_volunteer_hours() to authenticated, service_role;
grant execute on function public.kos_badges_parade_ready_trg() to authenticated, service_role;
grant execute on function public.kos_payments_classify_shop() to authenticated, service_role;
grant execute on function public.kos_payments_match_parade_guest() to authenticated, service_role;
grant execute on function public.kos_payments_shop_order_emails() to authenticated, service_role;

-- 2b. Access-control helpers used by Member Hub RPCs and officer tools.
--     Signed-in members and officers still call the RPCs that use them, and
--     those RPCs are SECURITY DEFINER, so they keep working.
revoke execute on function public.kos_actor_can_grant(p_tool text) from anon, public;
revoke execute on function public.kos_actor_grantable_tools() from anon, public;
revoke execute on function public.kos_actor_is_officer_board_or_chair() from anon, public;
revoke execute on function public.kos_legacy_can_manage_events() from anon, public;
revoke execute on function public.kos_legacy_can_manage_shop() from anon, public;
revoke execute on function public.kos_legacy_can_review_applications() from anon, public;
revoke execute on function public.kos_legacy_can_review_parade_guests() from anon, public;
revoke execute on function public.kos_legacy_can_review_volunteer_inquiries() from anon, public;
revoke execute on function public.kos_legacy_can_view_event_outreach() from anon, public;
revoke execute on function public.kos_legacy_can_view_payments() from anon, public;

grant execute on function public.kos_actor_can_grant(p_tool text) to authenticated, service_role;
grant execute on function public.kos_actor_grantable_tools() to authenticated, service_role;
grant execute on function public.kos_actor_is_officer_board_or_chair() to authenticated, service_role;
grant execute on function public.kos_legacy_can_manage_events() to authenticated, service_role;
grant execute on function public.kos_legacy_can_manage_shop() to authenticated, service_role;
grant execute on function public.kos_legacy_can_review_applications() to authenticated, service_role;
grant execute on function public.kos_legacy_can_review_parade_guests() to authenticated, service_role;
grant execute on function public.kos_legacy_can_review_volunteer_inquiries() to authenticated, service_role;
grant execute on function public.kos_legacy_can_view_event_outreach() to authenticated, service_role;
grant execute on function public.kos_legacy_can_view_payments() to authenticated, service_role;

commit;

-- Verification queries to run after applying (read-only):
--
-- select c.reloptions from pg_class c
--  where c.oid = 'public.v_badge_leaderboard'::regclass;
--   expect: {security_invoker=true}
--
-- select p.proname, p.proacl
--   from pg_proc p join pg_namespace n on n.oid = p.pronamespace
--  where n.nspname = 'public' and p.prosecdef
--    and has_function_privilege('anon', p.oid, 'EXECUTE')
--  order by 1;
--   expect: exactly the 17 public entry points listed above
--
-- Then re-run the Supabase security advisor and expect 0 ERROR lints.
