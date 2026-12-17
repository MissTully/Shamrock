-- TEST ONLY. Do not run this on the live database.
-- Builds a tiny schema, applies sql/kos_vanpool_seats.sql, and checks the seat cap,
-- member row access, Zeffy seat matching, the full van exception path, event matching,
-- and the driver Clover request. Mock names only. From the repository root:
--   createdb kos_vanpool_test
--   psql -v ON_ERROR_STOP=1 -d kos_vanpool_test -f tests/sql/vanpool-seats-harness.sql

\set ON_ERROR_STOP on
create extension if not exists pgcrypto;

create schema if not exists auth;
create or replace function auth.uid()
returns uuid language sql stable as $$
  select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid;
$$;
create or replace function auth.email()
returns text language sql stable as $$ select null::text; $$;
create or replace function auth.jwt()
returns jsonb language sql stable as $$ select '{}'::jsonb; $$;

do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then create role anon; end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then create role authenticated; end if;
end $$;

create table public.members (
  id uuid primary key, first_name text, last_name text, email text,
  membership_status text default 'active', merged_into uuid, partner_member_id uuid
);
create table public.profiles (id uuid primary key, member_id uuid);
create table public.events (
  id uuid primary key default gen_random_uuid(), name text, start_time timestamptz,
  source text default 'krewe', status text default 'published', event_type text,
  ticket_payment_url text
);
create table public.payments (
  id uuid primary key default gen_random_uuid(), provider text not null default 'zeffy',
  provider_event_id text unique, provider_payment_id text, amount_cents integer not null,
  currency text not null default 'usd', status text not null default 'succeeded',
  payer_email text, payer_name text, description text, product_kind text not null default 'other',
  member_id uuid references public.members(id), event_id uuid, membership_year integer,
  raw jsonb, created_at timestamptz not null default now()
);
create table public.clover_requests (
  id uuid primary key default gen_random_uuid(), member_id uuid, activity_code text,
  activity_label text, clovers integer check (clovers > 0), guest_count integer, event_name text,
  notes text, status text not null default 'pending', season_year integer,
  created_at timestamptz not null default now(), decided_at timestamptz, decided_by uuid,
  decision_note text, ledger_id uuid
);
create table public.officer_tools (
  tool_key text primary key, label text, description text, section text, sort_order int,
  report_group text, sensitive boolean
);
create table public.officer_title_tools (title_key text, tool_key text, primary key (title_key, tool_key));
insert into public.officer_tools (tool_key) values ('parade_security');
insert into public.officer_title_tools values ('chair_parade', 'parade_security');

-- Original van tables, as they are live today.
create table public.vanpools (
  id uuid primary key default gen_random_uuid(), van_name text not null, event text,
  capacity integer not null check (capacity >= 0), departure text, notes text,
  is_demo boolean default false, created_at timestamptz not null default now()
);
create table public.vanpool_reservations (
  id uuid primary key default gen_random_uuid(),
  vanpool_id uuid references public.vanpools(id) on delete cascade,
  member_id uuid references public.members(id) on delete set null,
  rider_name text not null, rider_email text, seats integer not null default 1 check (seats > 0),
  is_demo boolean default false, created_at timestamptz not null default now()
);
alter table public.vanpool_reservations enable row level security;
create policy vanpool_reservation_member_access on public.vanpool_reservations
  for all to authenticated using (true) with check (true);

-- Stubs for live helpers.
create or replace function public.is_krewe_officer() returns boolean language sql stable as $$
  select current_setting('kos.test_officer', true) = '1';
$$;
create or replace function public._clover_request_member_id() returns uuid language sql stable as $$
  select nullif(current_setting('kos.test_member', true), '')::uuid;
$$;
create or replace function public.craic_season_year(p_at timestamptz default now()) returns integer
language sql stable as $$
  select case when extract(month from timezone('America/New_York', p_at)) >= 7
    then extract(year from timezone('America/New_York', p_at))::int
    else extract(year from timezone('America/New_York', p_at))::int - 1 end;
$$;
create or replace function public.kos_ticket_url_key(p_url text) returns text language sql immutable as $$
  select nullif(regexp_replace(regexp_replace(lower(btrim(coalesce(p_url, ''))), '[?#].*$', ''), '/+$', ''), '');
$$;
create or replace function public.kos_normalize_event_key(p text) returns text language sql immutable as $$
  select nullif(regexp_replace(regexp_replace(lower(replace(replace(coalesce(p, ''), '&', ' and '), '+', ' and ')),
    '^kos[[:space:]_-]*', ''), '[^a-z0-9]+', '', 'g'), '');
$$;
create or replace function public.kos_match_member_by_email(p text) returns uuid language sql stable as $$
  select id from public.members where lower(email) = lower(btrim(p)) and merged_into is null limit 1;
$$;
create or replace function public.kos_match_member_by_name(p text) returns uuid language sql stable as $$
  select null::uuid;
$$;
create or replace function public.kos_locker_payment_size(p jsonb) returns text language sql stable as $$ select null::text; $$;
create or replace function public.kos_claim_locker_from_payment(p_id uuid, p jsonb) returns jsonb language sql as $$ select null::jsonb; $$;
create or replace function public.kos_dues_season_year() returns integer language sql stable as $$ select 2027; $$;
create table public.rsvp_calls (event_id uuid, member_id uuid);
create or replace function public.kos_auto_rsvp_from_payment(p_event_id uuid, p_member_id uuid, p_guests integer, p_note text, p_payment_id uuid, p_amount_cents integer)
returns jsonb language plpgsql as $$
begin
  insert into public.rsvp_calls values (p_event_id, p_member_id);
  return jsonb_build_object('ok', true);
end; $$;
create or replace function public.kos_find_raffle_for_payment(p jsonb, p_event uuid) returns uuid language sql stable as $$ select null::uuid; $$;
create or replace function public.kos_credit_raffle_from_payment(a uuid, b uuid, c int, d uuid, e text, f text) returns jsonb language sql as $$ select null::jsonb; $$;
create or replace function public.kos_dues_quote(y int, l text) returns jsonb language sql stable as $$ select '{}'::jsonb; $$;
create or replace function public.kos_dues_fallback_amount(l text) returns numeric language sql stable as $$ select 0::numeric; $$;
create or replace function public.kos_dues_invoice_due_date(y int) returns date language sql stable as $$ select current_date; $$;

-- Mock data.
insert into public.members (id, first_name, last_name, email) values
  ('11111111-1111-4111-8111-000000000001', 'Mock', 'Rider', 'mock.rider@example.com'),
  ('11111111-1111-4111-8111-000000000002', 'Mock', 'Driver', 'mock.driver@example.com'),
  ('11111111-1111-4111-8111-000000000003', 'Mock', 'Other', 'mock.other@example.com');
insert into public.events (id, name, start_time, event_type, ticket_payment_url) values
  ('22222222-2222-4222-8222-000000000001', 'Mock Children''s Parade', now() + interval '30 days', 'parade', null),
  ('22222222-2222-4222-8222-000000000002', 'Mock Bar Crawl', now() + interval '10 days', 'social', 'https://www.zeffy.com/en-US/ticketing/mock-bar-crawl');

\i sql/kos_vanpool_seats.sql
\i sql/kos_vanpool_seats.sql

select set_config('kos.test_officer', '1', false);
select set_config('request.jwt.claim.sub', '99999999-9999-4999-8999-999999999999', false);

\echo '== Officer saves a draft van with the defaults'
do $$
declare r jsonb; v uuid;
begin
  r := public.officer_save_vanpool(jsonb_build_object(
    'van_name', 'Mock Tram', 'event_id', '22222222-2222-4222-8222-000000000001',
    'departure_at', (now() + interval '30 days')::text, 'pickup_location', 'Mock lot',
    'notes', 'Mock data'));
  assert (r->>'ok')::boolean, r::text;
  v := (r->'vanpool'->>'id')::uuid;
  assert (select capacity from vanpools where id = v) = 30, 'default capacity 30';
  assert (select price_cents from vanpools where id = v) = 1000, 'default price 1000';
  assert (select status from vanpools where id = v) = 'draft', 'starts as draft';
  perform set_config('kos.van', v::text, false);
end $$;

\echo '== Open needs a Zeffy link, and the link can not be an event ticket link'
do $$
declare r jsonb; v uuid := current_setting('kos.van')::uuid;
begin
  r := public.officer_set_vanpool_status(v, 'open');
  assert not (r->>'ok')::boolean and r->>'message' like '%Zeffy campaign link%', r::text;
  r := public.officer_save_vanpool(jsonb_build_object('id', v, 'van_name', 'Mock Tram',
    'event_id', '22222222-2222-4222-8222-000000000001', 'departure_at', (now() + interval '30 days')::text,
    'pickup_location', 'Mock lot', 'payment_url', 'https://www.zeffy.com/en-US/ticketing/mock-bar-crawl/'));
  assert not (r->>'ok')::boolean and r->>'message' like '%event ticket link%', r::text;
  r := public.officer_save_vanpool(jsonb_build_object('id', v, 'van_name', 'Mock Tram',
    'event_id', '22222222-2222-4222-8222-000000000001', 'departure_at', (now() + interval '30 days')::text,
    'pickup_location', 'Mock lot', 'capacity', 3, 'payment_url', 'https://www.zeffy.com/en-US/ticketing/mock-tram-seat'));
  assert (r->>'ok')::boolean, r::text;
  r := public.officer_set_vanpool_status(v, 'open');
  assert (r->>'ok')::boolean, r::text;
end $$;

\echo '== Another van and an event can not reuse the van link'
do $$
declare r jsonb; failed boolean := false;
begin
  r := public.officer_save_vanpool(jsonb_build_object('van_name', 'Mock Tram Two',
    'payment_url', 'https://www.zeffy.com/en-US/ticketing/Mock-Tram-Seat?x=1'));
  assert not (r->>'ok')::boolean and r->>'message' like '%Another van%', r::text;
  begin
    update events set ticket_payment_url = 'https://www.zeffy.com/en-US/ticketing/mock-tram-seat'
     where name = 'Mock Bar Crawl';
  exception when raise_exception then failed := true;
  end;
  assert failed, 'event can not take the van link';
end $$;

\echo '== Zeffy payment books paid seats, matched by email, and RSVPs nobody to the parade'
do $$
declare r jsonb; v uuid := current_setting('kos.van')::uuid;
begin
  r := public.kos_record_payment(jsonb_build_object(
    'provider', 'zeffy', 'provider_event_id', 'evt-1', 'provider_payment_id', 'pay-1',
    'amount_cents', 2000, 'payer_email', 'Mock.Rider@example.com', 'payer_name', 'Mock Rider',
    'ticket_count', 2, 'campaign_slug', 'mock-tram-seat',
    'description', 'Mock Children''s Parade Mock Tram seat', 'product_kind', 'event'));
  assert (r->>'ok')::boolean, r::text;
  assert r->'vanpool'->>'ok' = 'true', r::text;
  assert r->>'event_id' is null, 'no event match for a van payment';
  assert (select count(*) from rsvp_calls) = 0, 'no RSVP created';
  assert (select seats from vanpool_reservations where vanpool_id = v and paid) = 2, 'two seats';
  assert (select member_id from vanpool_reservations where vanpool_id = v and paid) = '11111111-1111-4111-8111-000000000001', 'matched by email';
  -- Same delivery again: no second booking.
  r := public.kos_record_payment(jsonb_build_object(
    'provider', 'zeffy', 'provider_event_id', 'evt-1b', 'provider_payment_id', 'pay-1',
    'amount_cents', 2000, 'payer_email', 'mock.rider@example.com', 'ticket_count', 2,
    'campaign_url', 'https://www.zeffy.com/en-US/ticketing/mock-tram-seat'));
  assert (select coalesce(sum(seats), 0) from vanpool_reservations where vanpool_id = v) = 2, 'idempotent';
end $$;

\echo '== Event payments still match their event'
do $$
declare r jsonb;
begin
  r := public.kos_record_payment(jsonb_build_object(
    'provider', 'zeffy', 'provider_event_id', 'evt-2', 'provider_payment_id', 'pay-2',
    'amount_cents', 2500, 'payer_email', 'mock.other@example.com', 'ticket_count', 1,
    'campaign_slug', 'mock-bar-crawl', 'description', 'Mock Bar Crawl', 'product_kind', 'event'));
  assert r->>'event_id' = '22222222-2222-4222-8222-000000000002', r::text;
  assert r->'vanpool' = 'null'::jsonb or r->'vanpool' is null, r::text;
end $$;

\echo '== A payment that would overbook goes to exceptions'
do $$
declare r jsonb; v uuid := current_setting('kos.van')::uuid;
begin
  r := public.kos_record_payment(jsonb_build_object(
    'provider', 'zeffy', 'provider_event_id', 'evt-3', 'provider_payment_id', 'pay-3',
    'amount_cents', 2000, 'payer_email', 'mock.other@example.com', 'ticket_count', 2,
    'campaign_url', 'https://www.zeffy.com/en-US/ticketing/mock-tram-seat'));
  assert r->'vanpool'->>'reason' = 'van_full', r::text;
  assert (select coalesce(sum(seats), 0) from vanpool_reservations where vanpool_id = v and status in ('reserved','paid')) = 2, 'not overbooked';
  assert (select count(*) from vanpool_payment_exceptions where status = 'open' and reason = 'van_full') = 1, 'exception filed';
  assert jsonb_array_length(public.officer_vanpools()->'exceptions') = 1, 'officer sees it';
end $$;

\echo '== The seat cap trigger blocks any writer'
do $$
declare v uuid := current_setting('kos.van')::uuid; failed boolean := false;
begin
  begin
    insert into vanpool_reservations (vanpool_id, rider_name, seats, status, paid) values (v, 'Mock Extra', 2, 'paid', true);
  exception when others then failed := true;
  end;
  assert failed, 'cap trigger blocks the insert';
  failed := false;
  begin
    update vanpools set capacity = 1 where id = v;
  exception when others then failed := true;
  end;
  assert failed, 'capacity can not drop below seats taken';
end $$;

\echo '== Member view shows counts only, and the member''s own seats'
do $$
declare r jsonb; van jsonb;
begin
  perform set_config('kos.test_officer', '0', false);
  perform set_config('kos.test_member', '11111111-1111-4111-8111-000000000001', false);
  r := public.member_vanpools();
  van := r->'vans'->0;
  assert (van->>'seats_left')::int = 1, van::text;
  assert (van->>'my_paid_seats')::int = 2, van::text;
  assert (van->>'driver_needed')::boolean, van::text;
  assert van->>'payment_url' = 'https://www.zeffy.com/en-US/ticketing/mock-tram-seat', van::text;
  assert r::text not like '%mock.rider%' and r::text not like '%Mock Rider%', 'no rider names or emails';
  r := public.officer_vanpools();
  assert not (r->>'ok')::boolean, 'members can not open the officer manifest';
end $$;

\echo '== A member can not mark a seat paid'
do $$
declare failed boolean := false; v uuid := current_setting('kos.van')::uuid;
begin
  perform set_config('request.jwt.claim.sub', '88888888-8888-4888-8888-888888888888', false);
  begin
    update vanpool_reservations set amount_cents = 0 where vanpool_id = v and paid;
  exception when raise_exception then failed := true;
  end;
  assert failed, 'member write guard';
end $$;

\echo '== Volunteer to drive, officer confirms, one pending 60 Clover request'
do $$
declare r jsonb; v uuid := current_setting('kos.van')::uuid; offer uuid;
begin
  perform set_config('kos.test_member', '11111111-1111-4111-8111-000000000002', false);
  r := public.member_volunteer_vanpool_driver(v, 'Mock note');
  assert (r->>'ok')::boolean, r::text;
  assert (select count(*) from clover_requests) = 0, 'no request before confirm';
  perform set_config('kos.test_officer', '1', false);
  offer := (public.officer_vanpools()->'vans'->0->'driver_offers'->0->>'id')::uuid;
  r := public.officer_decide_vanpool_driver_offer(offer, true);
  assert (r->>'ok')::boolean, r::text;
  assert (select count(*) from clover_requests
          where member_id = '11111111-1111-4111-8111-000000000002'
            and activity_code = 'volunteer_priority' and clovers = 60 and status = 'pending') = 1, 'pending request';
  -- Saving the van again does not file a second request.
  r := public.officer_save_vanpool(jsonb_build_object('id', v, 'van_name', 'Mock Tram',
    'event_id', '22222222-2222-4222-8222-000000000001', 'departure_at', (now() + interval '30 days')::text,
    'pickup_location', 'Mock lot', 'capacity', 3, 'payment_url', 'https://www.zeffy.com/en-US/ticketing/mock-tram-seat'));
  assert (r->>'ok')::boolean, r::text;
  assert (select count(*) from clover_requests) = 1, 'still one request';
  -- Change driver: the old pending request is withdrawn and a new one is filed.
  r := public.officer_set_vanpool_driver(v, '11111111-1111-4111-8111-000000000003', null);
  assert (select status from clover_requests where member_id = '11111111-1111-4111-8111-000000000002') = 'denied', 'old withdrawn';
  assert (select count(*) from clover_requests where member_id = '11111111-1111-4111-8111-000000000003' and status = 'pending') = 1, 'new pending';
  -- A text-only driver gets no request.
  r := public.officer_set_vanpool_driver(v, null, 'Mock outside driver');
  assert (select count(*) from clover_requests where status = 'pending') = 0, 'no pending for text driver';
end $$;

\echo '== Capacity can change, but never below the seats taken'
do $$
declare r jsonb; v uuid := current_setting('kos.van')::uuid;
begin
  perform set_config('kos.test_officer', '1', false);
  r := public.officer_save_vanpool(jsonb_build_object('id', v, 'van_name', 'Mock Tram',
    'event_id', '22222222-2222-4222-8222-000000000001', 'departure_at', (now() + interval '30 days')::text,
    'pickup_location', 'Mock lot', 'capacity', 1, 'payment_url', 'https://www.zeffy.com/en-US/ticketing/mock-tram-seat'));
  assert not (r->>'ok')::boolean and r->>'code' = 'capacity_below_taken', r::text;
  assert r->>'message' like 'This van already has 2 seats taken. Capacity can not go below 2.%', r::text;
  r := public.officer_save_vanpool(jsonb_build_object('id', v, 'van_name', 'Mock Tram',
    'event_id', '22222222-2222-4222-8222-000000000001', 'departure_at', (now() + interval '30 days')::text,
    'pickup_location', 'Mock lot', 'capacity', 12, 'payment_url', 'https://www.zeffy.com/en-US/ticketing/mock-tram-seat'));
  assert (r->>'ok')::boolean and (r->'vanpool'->>'capacity')::int = 12, r::text;
end $$;

\echo '== A free van opens without a Zeffy link and members reserve in the Hub'
do $$
declare r jsonb; f uuid; failed boolean := false;
begin
  perform set_config('kos.test_officer', '1', false);
  perform set_config('request.jwt.claim.sub', '99999999-9999-4999-8999-999999999999', false);
  r := public.officer_save_vanpool(jsonb_build_object('van_name', 'Mock Free Van',
    'event_id', '22222222-2222-4222-8222-000000000001', 'departure_at', (now() + interval '30 days')::text,
    'pickup_location', 'Mock lot', 'capacity', 2, 'price_cents', 0));
  assert (r->>'ok')::boolean, r::text;
  f := (r->'vanpool'->>'id')::uuid;
  perform set_config('kos.freevan', f::text, false);
  r := public.officer_set_vanpool_status(f, 'open');
  assert (r->>'ok')::boolean, r::text;

  perform set_config('kos.test_officer', '0', false);
  perform set_config('request.jwt.claim.sub', '77777777-7777-4777-8777-777777777777', false);
  perform set_config('kos.test_member', '11111111-1111-4111-8111-000000000003', false);
  r := public.member_reserve_vanpool_seat(f, 1);
  assert (r->>'ok')::boolean and r->>'message' like 'Your seat is reserved%', r::text;
  assert (select status from vanpool_reservations where vanpool_id = f) = 'reserved', 'confirmed right away';
  r := public.member_vanpools();
  assert (select (x->>'is_free')::boolean and (x->>'my_reserved_seats')::int = 1 and x->>'payment_url' is null
            from jsonb_array_elements(r->'vans') x where x->>'id' = f::text), r::text;
  -- Asking for more than the seats left fails on the server cap.
  r := public.member_reserve_vanpool_seat(f, 3);
  assert not (r->>'ok')::boolean and r->>'message' like '%full%', r::text;
  perform set_config('kos.test_member', '11111111-1111-4111-8111-000000000001', false);
  r := public.member_reserve_vanpool_seat(f, 1);
  assert (r->>'ok')::boolean, r::text;
  perform set_config('kos.test_member', '11111111-1111-4111-8111-000000000002', false);
  r := public.member_reserve_vanpool_seat(f, 1);
  assert not (r->>'ok')::boolean, 'van is full: ' || r::text;
  -- Members can not reserve on a paid van, by RPC or by a direct insert.
  r := public.member_reserve_vanpool_seat(current_setting('kos.van')::uuid, 1);
  assert not (r->>'ok')::boolean and r->>'message' like '%sold on Zeffy%', r::text;
  begin
    insert into vanpool_reservations (vanpool_id, rider_name, seats) values (current_setting('kos.van')::uuid, 'Mock', 1);
  exception when raise_exception then failed := true;
  end;
  assert failed, 'direct insert on a paid van is blocked';
  -- Cancel frees the seat.
  perform set_config('kos.test_member', '11111111-1111-4111-8111-000000000001', false);
  r := public.member_cancel_vanpool_seat(f);
  assert (r->>'ok')::boolean, r::text;
  assert public.kos_vanpool_seats_taken(f, null) = 1, 'one seat left taken';
end $$;

\echo '== Switching price keeps every seat; paid seats are never dropped'
do $$
declare r jsonb; v uuid := current_setting('kos.van')::uuid; f uuid := current_setting('kos.freevan')::uuid;
begin
  perform set_config('kos.test_officer', '1', false);
  perform set_config('request.jwt.claim.sub', '99999999-9999-4999-8999-999999999999', false);
  perform public.officer_set_vanpool_status(v, 'open');
  -- Paid van goes free: the 2 paid seats stay.
  r := public.officer_save_vanpool(jsonb_build_object('id', v, 'van_name', 'Mock Tram',
    'event_id', '22222222-2222-4222-8222-000000000001', 'departure_at', (now() + interval '30 days')::text,
    'pickup_location', 'Mock lot', 'capacity', 12, 'price_cents', 0,
    'payment_url', 'https://www.zeffy.com/en-US/ticketing/mock-tram-seat'));
  assert (r->>'ok')::boolean and r->>'message' like '%2 paid seats stay%', r::text;
  assert (select coalesce(sum(seats), 0) from vanpool_reservations where vanpool_id = v and status = 'paid') = 2, 'paid seats kept';
  -- Free van goes paid while open: needs a link, and the free seat stays.
  r := public.officer_save_vanpool(jsonb_build_object('id', f, 'van_name', 'Mock Free Van',
    'event_id', '22222222-2222-4222-8222-000000000001', 'departure_at', (now() + interval '30 days')::text,
    'pickup_location', 'Mock lot', 'capacity', 2, 'price_cents', 500));
  assert not (r->>'ok')::boolean and r->>'message' like '%Zeffy link%', r::text;
  r := public.officer_save_vanpool(jsonb_build_object('id', f, 'van_name', 'Mock Free Van',
    'event_id', '22222222-2222-4222-8222-000000000001', 'departure_at', (now() + interval '30 days')::text,
    'pickup_location', 'Mock lot', 'capacity', 2, 'price_cents', 500,
    'payment_url', 'https://www.zeffy.com/en-US/ticketing/mock-free-van'));
  assert (r->>'ok')::boolean and r->>'message' like '%1 free seats reserved earlier stay%', r::text;
  assert public.kos_vanpool_seats_taken(f, null) = 1, 'free seat kept';
  perform public.officer_set_vanpool_status(v, 'closed');
end $$;

\echo '== Delete refuses a van with paid riders; a closed van turns payments into exceptions'
do $$
declare r jsonb; v uuid := current_setting('kos.van')::uuid;
begin
  r := public.officer_delete_vanpool(v);
  assert not (r->>'ok')::boolean, r::text;
  r := public.officer_set_vanpool_status(v, 'closed');
  assert (r->>'ok')::boolean, r::text;
  r := public.kos_record_payment(jsonb_build_object(
    'provider', 'zeffy', 'provider_event_id', 'evt-4', 'provider_payment_id', 'pay-4',
    'amount_cents', 1000, 'payer_email', 'mock.other@example.com', 'ticket_count', 1,
    'campaign_url', 'https://www.zeffy.com/en-US/ticketing/mock-tram-seat'));
  assert r->'vanpool'->>'reason' = 'van_not_open', r::text;
end $$;

\echo 'ALL VANPOOL CHECKS PASSED'
