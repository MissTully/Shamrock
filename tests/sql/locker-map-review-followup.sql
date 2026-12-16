-- TEST ONLY: follow-up review findings. Mock data only. Run on a fresh throwaway database (tests/sql/locker-desk-harness.sql plus the locker detail and renewals files), after tests/sql/locker-map-review-jwt.sql.
\set ON_ERROR_STOP on
set client_min_messages = warning;
insert into members (id, first_name, last_name, email) values
 ('22222222-2222-4222-8222-222222222205','Mock','Mail','mock.mail@example.com'),
 ('22222222-2222-4222-8222-222222222206','Mock','Late','mock.late@example.com')
on conflict do nothing;
insert into lockers (locker_number, size, status)
select n, case when n like 'RS%' then 'small' else 'large' end, 'available'
from unnest(array['LL1','LL3','LL5','RL1','RL4','RL6','RL7','RL8','RS3','RS4','RS5','RS6','RS7','RS8','RS9','RS10','RS11','RS12','RS13','RS14','RS15']) n
where not exists (select 1 from lockers l where l.locker_number = n);
\i sql/kos_locker_map.sql
select set_config('request.jwt.claim.sub', '99999999-9999-4999-8999-999999999999', false);
select set_config('kos.locker_officer', '1', false);
-- RS8 held by Mock Mail through holder_email only (no member_id)
update lockers set status = 'assigned', member_id = null, holder_name = 'Mock Mail', holder_email = 'mock.mail@example.com', payment_unverified = false where locker_number = 'RS8';
update lockers set payment_id = null where false;

\echo '== email-only holder switches RS8 to RS9'
select set_config('kos.test_member', '22222222-2222-4222-8222-222222222205', false);
select set_config('kos.test_email', 'mock.mail@example.com', false);
select member_locker_map() -> 'lockers' @> '[{"locker_number":"RS8","state":"mine"}]' as rs8_mine;
select member_hold_locker((select id from lockers where locker_number='RS9'), (select id from lockers where locker_number='RS8')) ->> 'kind' as switch_kind;
insert into payments (id, amount_cents, description, member_id, payer_email, status)
values ('44444444-4444-4444-8444-444444444451', 7500, 'Krewe locker rental - Small', '22222222-2222-4222-8222-222222222205', 'mock.mail@example.com', 'succeeded');
select kos_claim_locker_from_payment('44444444-4444-4444-8444-444444444451', '{"description":"Krewe locker rental - Small","amount_cents":7500}') -> 'lockers' as switch_claim;
select locker_number, status, holder_email from lockers where locker_number in ('RS8','RS9') order by 1;

\echo '== two-locker payment with no hold goes to exceptions; first credit claim leaves one credit'
insert into payments (id, amount_cents, description, member_id, payer_email, status)
values ('44444444-4444-4444-8444-444444444452', 15000, 'Krewe locker rental - Small', '22222222-2222-4222-8222-222222222206', 'mock.late@example.com', 'succeeded');
select kos_claim_locker_from_payment('44444444-4444-4444-8444-444444444452', '{"description":"Krewe locker rental - Small","amount_cents":15000,"payer_email":"mock.late@example.com"}') ->> 'reason' as no_hold;
select set_config('kos.test_officer', '1', false);
select jsonb_array_length(officer_locker_map()->'exceptions') as exceptions_before;
select set_config('kos.test_member', '22222222-2222-4222-8222-222222222206', false);
select member_locker_map() -> 'credits' as credits_before;
select member_hold_locker((select id from lockers where locker_number='RS10')) ->> 'credit' as first_credit;
select member_locker_map() -> 'credits' as credits_after_one;
select status from locker_payment_exceptions where payment_id = '44444444-4444-4444-8444-444444444452';
select jsonb_array_length(officer_locker_map()->'exceptions') as exceptions_after_one;
select member_hold_locker((select id from lockers where locker_number='RS11')) ->> 'credit' as second_credit;
select member_locker_map() -> 'credits' as credits_after_two;
select status from locker_payment_exceptions where payment_id = '44444444-4444-4444-8444-444444444452';
select jsonb_array_length(officer_locker_map()->'exceptions') as exceptions_after_two;
