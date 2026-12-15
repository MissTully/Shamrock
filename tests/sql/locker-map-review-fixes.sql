-- TEST ONLY: review fixes for PR 295 (double count, ownership NULL, waiting list credit). Mock data only.
\set ON_ERROR_STOP on
set client_min_messages = warning;
insert into members (id, first_name, last_name, email) values
 ('22222222-2222-4222-8222-222222222201','Mock','One','mock.one@example.com'),
 ('22222222-2222-4222-8222-222222222202','Mock','Two','mock.two@example.com'),
 ('22222222-2222-4222-8222-222222222203','Mock','Wait','mock.wait@example.com'),
 ('22222222-2222-4222-8222-222222222204','Mock','Pair','mock.pair@example.com')
on conflict do nothing;
insert into lockers (locker_number, size, status)
select n, case when n like 'RS%' then 'small' else 'large' end, 'available'
from unnest(array['LL1','LL3','LL5','RL1','RL4','RL6','RL7','RL8','RS3','RS4','RS5','RS6','RS7','RS8','RS9','RS10','RS11','RS12','RS13','RS14','RS15']) n
where not exists (select 1 from lockers l where l.locker_number = n);
\i sql/kos_locker_map.sql
select set_config('request.jwt.claim.sub', '99999999-9999-4999-8999-999999999999', false);

\echo '== Bug 2: switch from an unlinked locker held by someone else (LL2 has no member_id or holder_email)'
select set_config('kos.locker_officer', '1', false);
update lockers set member_id = '11111111-1111-4111-8111-111111111102' where locker_number = 'RS2';
select set_config('kos.test_member', '22222222-2222-4222-8222-222222222201', false);
select public.kos_locker_is_mine(l, '22222222-2222-4222-8222-222222222201', 'mock.one@example.com') as is_mine_ll2 from lockers l where locker_number = 'LL2';
select member_hold_locker((select id from lockers where locker_number='LL3'), (select id from lockers where locker_number='LL2')) ->> 'message' as switch_from_unlinked_other;
select member_hold_locker((select id from lockers where locker_number='LL2')) ->> 'message' as tap_unlinked_other;
select member_locker_map() -> 'lockers' @> '[{"locker_number":"LL2","state":"taken"}]' as ll2_taken_on_map;

\echo '== Bug 1: two-locker payment, claim one locker, one credit should remain'
insert into payments (id, amount_cents, description, member_id, payer_email, status)
values ('44444444-4444-4444-8444-444444444421', 15000, 'Krewe locker rental - Small', '22222222-2222-4222-8222-222222222204', 'mock.pair@example.com', 'succeeded');
select set_config('kos.test_member', '22222222-2222-4222-8222-222222222204', false);
select member_locker_map() -> 'credits' as pair_credits_before;
select member_hold_locker((select id from lockers where locker_number='RS4')) ->> 'credit' as first_claim_credit;
select member_locker_map() -> 'credits' as pair_credits_after_one;
select member_hold_locker((select id from lockers where locker_number='RS5')) ->> 'credit' as second_claim_credit;
select member_locker_map() -> 'credits' as pair_credits_after_two;
select locker_number, status from lockers where locker_number in ('RS4','RS5') order by 1;

\echo '== Bug 4: paid waiting list row with no locker is a credit'
insert into payments (id, amount_cents, description, member_id, payer_email, status)
values ('44444444-4444-4444-8444-444444444431', 7500, 'Krewe locker rental - Small', '22222222-2222-4222-8222-222222222203', 'mock.wait@example.com', 'succeeded');
insert into locker_reservations (member_id, requester_name, requester_email, size, status, payment_id)
values ('22222222-2222-4222-8222-222222222203', 'Mock Wait', 'mock.wait@example.com', 'small', 'queued', '44444444-4444-4444-8444-444444444431');
select set_config('kos.test_member', '22222222-2222-4222-8222-222222222203', false);
select member_locker_map() -> 'credits' as wait_credits;
select member_hold_locker((select id from lockers where locker_number='RS6')) ->> 'message' as wait_claim;
select locker_number, status, payment_id from lockers where locker_number = 'RS6';
select status, locker_id from locker_reservations where payment_id = '44444444-4444-4444-8444-444444444431' order by status;


-- Bug 5: a switch payment must not free the source locker if an officer reassigned it.
\echo '== Bug 5: switch source reassigned by an officer before payment'
select set_config('kos.test_member', '11111111-1111-4111-8111-111111111102', false);
select member_hold_locker((select id from lockers where locker_number='RS10'), (select id from lockers where locker_number='RS2')) ->> 'kind' as switch_hold;
select set_config('kos.locker_officer', '1', false);
update lockers set member_id = '22222222-2222-4222-8222-222222222202', holder_name = 'Mock Two', holder_email = 'mock.two@example.com' where locker_number = 'RS2';
insert into payments (id, amount_cents, description, member_id, payer_email, status)
values ('44444444-4444-4444-8444-444444444441', 7500, 'Krewe locker rental - Small', '11111111-1111-4111-8111-111111111102', null, 'succeeded');
select kos_claim_locker_from_payment('44444444-4444-4444-8444-444444444441', '{"description":"Krewe locker rental - Small","amount_cents":7500}') -> 'lockers' as switch_claim;
select locker_number, status, member_id, holder_name from lockers where locker_number in ('RS2','RS10') order by 1;
