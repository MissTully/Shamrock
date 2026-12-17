-- Krewe of Shamrock: van pools sell seats on their own Zeffy campaign.
-- NOT APPLIED. Run in the Supabase SQL editor on oazwkwflgbthojvnclfc only
-- right before the matching pull request is merged, and only after Melissa approves.
-- The website does not run this file. Safe to re-run.
--
-- What this adds:
--   * vanpools: price_cents, payment_url, departure_at, pickup_location,
--     driver_member_id, driver_name, priority_driver, status (draft, open, closed),
--     driver_clover_request_id, updated_at.
--   * A van's payment_url is its own Zeffy campaign. It must be unique across vans
--     and must not equal any events.ticket_payment_url (checked both ways).
--   * vanpool_reservations: paid, payment_id, payment_reference, amount_cents,
--     status (reserved, paid, cancelled, refunded), updated_at.
--   * A seat cap trigger: active seats on a van can never pass its capacity.
--   * Reservation row level security: members read and change only their own rows.
--     Officers (is_krewe_officer or the vanpools tool) can do everything.
--     Members cannot mark their own seat paid.
--   * member_vanpools(): open and closed vans with counts and seats left only.
--     No other rider's name or email.
--   * officer_vanpools(), officer_save_vanpool(), officer_set_vanpool_status(),
--     officer_delete_vanpool(), officer_set_vanpool_driver(),
--     officer_decide_vanpool_driver_offer(), officer_vanpool_resolve_exception().
--   * member_volunteer_vanpool_driver(), member_withdraw_vanpool_driver().
--   * vanpool_driver_offers: "Volunteer to drive" requests for an officer to confirm.
--   * When a confirmed driver is set on a van with priority_driver, a pending
--     60 Clover "Priority shift bonus" request (activity volunteer_priority) is
--     filed for that driver. Officers approve it in Approvals. Nothing is awarded here.
--   * Zeffy: kos_find_vanpool_for_payment(p) matches the campaign URL or slug to
--     vanpools.payment_url. kos_find_event_for_payment returns no event for a van
--     payment, so van tickets never RSVP anyone to the parade. kos_record_payment
--     calls kos_claim_vanpool_seats_from_payment, which books paid seats (seats =
--     ticket quantity) for the payer, matched by email when possible. A payment
--     that would overbook, or that reaches a van that is not open, goes to
--     vanpool_payment_exceptions for an officer instead.
--   * Officer tool key vanpools, on the same titles that already have parade_security.
--
-- kos_record_payment below is the live definition read on 2026-12-17, with only
-- the lines marked "VANPOOL" added. kos_find_event_for_payment is the live
-- definition with only the first check added. Re-read the live bodies before
-- applying if either function changed after that date.

-- ---------------------------------------------------------------------------
-- 1) Columns
-- ---------------------------------------------------------------------------
alter table public.vanpools
  add column if not exists price_cents integer,
  add column if not exists payment_url text,
  add column if not exists departure_at timestamptz,
  add column if not exists pickup_location text,
  add column if not exists driver_member_id uuid,
  add column if not exists driver_name text,
  add column if not exists priority_driver boolean not null default true,
  add column if not exists status text not null default 'draft',
  add column if not exists event_id uuid,
  add column if not exists driver_clover_request_id uuid,
  add column if not exists updated_at timestamptz not null default now();

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'vanpools_driver_member_id_fkey'
                  and conrelid = 'public.vanpools'::regclass) then
    alter table public.vanpools
      add constraint vanpools_driver_member_id_fkey
      foreign key (driver_member_id) references public.members(id) on delete set null;
  end if;
  if not exists (select 1 from pg_constraint where conname = 'vanpools_event_id_fkey'
                  and conrelid = 'public.vanpools'::regclass) then
    alter table public.vanpools
      add constraint vanpools_event_id_fkey
      foreign key (event_id) references public.events(id) on delete set null;
  end if;
end $$;

alter table public.vanpools drop constraint if exists vanpools_status_check;
alter table public.vanpools
  add constraint vanpools_status_check check (status in ('draft', 'open', 'closed'));

alter table public.vanpools drop constraint if exists vanpools_price_cents_check;
alter table public.vanpools
  add constraint vanpools_price_cents_check check (price_cents is null or price_cents >= 0);

alter table public.vanpools drop constraint if exists vanpools_payment_url_check;
alter table public.vanpools
  add constraint vanpools_payment_url_check
  check (payment_url is null or payment_url ~* '^https://');

-- An open van always has its own link, a price, a departure, and a pickup place.
alter table public.vanpools drop constraint if exists vanpools_open_ready_check;
alter table public.vanpools
  add constraint vanpools_open_ready_check check (
    status <> 'open'
    or (price_cents is not null and (price_cents = 0 or payment_url is not null)
        and departure_at is not null and nullif(btrim(coalesce(pickup_location, '')), '') is not null
        and coalesce(capacity, 0) > 0)
  );

create unique index if not exists vanpools_payment_url_key_uidx
  on public.vanpools (public.kos_ticket_url_key(payment_url))
  where payment_url is not null;

comment on column public.vanpools.payment_url is
  'This van''s own Zeffy campaign link. Unique across vans and never the same as an events.ticket_payment_url.';
comment on column public.vanpools.priority_driver is
  'When true, a confirmed driver gets a pending 60 Clover Priority shift bonus request for officer approval.';
comment on column public.vanpools.status is
  'draft: officers only. open: members can buy seats. closed: shown, no new seats.';

alter table public.vanpool_reservations
  add column if not exists paid boolean not null default false,
  add column if not exists payment_id uuid,
  add column if not exists payment_reference text,
  add column if not exists amount_cents integer,
  add column if not exists status text not null default 'reserved',
  add column if not exists updated_at timestamptz not null default now();

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'vanpool_reservations_payment_id_fkey'
                  and conrelid = 'public.vanpool_reservations'::regclass) then
    alter table public.vanpool_reservations
      add constraint vanpool_reservations_payment_id_fkey
      foreign key (payment_id) references public.payments(id) on delete set null;
  end if;
end $$;

alter table public.vanpool_reservations drop constraint if exists vanpool_reservations_status_check;
alter table public.vanpool_reservations
  add constraint vanpool_reservations_status_check
  check (status in ('reserved', 'paid', 'cancelled', 'refunded'));

-- One Zeffy payment books seats once.
create unique index if not exists vanpool_reservations_payment_uidx
  on public.vanpool_reservations (payment_id) where payment_id is not null;
create index if not exists vanpool_reservations_van_idx
  on public.vanpool_reservations (vanpool_id, status);
create index if not exists vanpool_reservations_member_idx
  on public.vanpool_reservations (member_id);

create table if not exists public.vanpool_driver_offers (
  id uuid primary key default gen_random_uuid(),
  vanpool_id uuid not null references public.vanpools(id) on delete cascade,
  member_id uuid not null references public.members(id) on delete cascade,
  status text not null default 'offered' check (status in ('offered', 'confirmed', 'declined', 'withdrawn')),
  note text,
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decided_by uuid
);
create unique index if not exists vanpool_driver_offers_one_open
  on public.vanpool_driver_offers (vanpool_id, member_id) where status = 'offered';
alter table public.vanpool_driver_offers enable row level security;
revoke all on public.vanpool_driver_offers from anon, authenticated;

create table if not exists public.vanpool_payment_exceptions (
  id uuid primary key default gen_random_uuid(),
  payment_id uuid not null unique references public.payments(id) on delete cascade,
  vanpool_id uuid references public.vanpools(id) on delete set null,
  member_id uuid references public.members(id) on delete set null,
  payer_name text,
  payer_email text,
  seats integer,
  amount_cents integer,
  reason text not null,
  status text not null default 'open' check (status in ('open', 'resolved')),
  note text,
  created_at timestamptz not null default now(),
  resolved_at timestamptz,
  resolved_by uuid
);
comment on table public.vanpool_payment_exceptions is
  'Van seat payments that could not be booked (van full or not open). Officers refund or move the rider by hand, then resolve.';
alter table public.vanpool_payment_exceptions enable row level security;
revoke all on public.vanpool_payment_exceptions from anon, authenticated;

-- ---------------------------------------------------------------------------
-- 2) Helpers
-- ---------------------------------------------------------------------------
create or replace function public.kos_vanpool_is_officer()
returns boolean
language plpgsql
stable
security definer
set search_path to 'public'
as $fn$
declare
  v_ok boolean := false;
begin
  if current_setting('kos.vanpool_officer', true) = '1' then
    return true;
  end if;
  v_ok := coalesce(public.is_krewe_officer(), false);
  if not v_ok and to_regprocedure('public.has_tool(text)') is not null then
    execute 'select public.has_tool($1)' into v_ok using 'vanpools';
  end if;
  return coalesce(v_ok, false);
end;
$fn$;
revoke all on function public.kos_vanpool_is_officer() from public, anon;
grant execute on function public.kos_vanpool_is_officer() to authenticated;

-- The signed-in member: profile link first, then the auth email.
create or replace function public.kos_vanpool_me()
returns uuid
language sql
stable
security definer
set search_path to 'public'
as $fn$
  select public._clover_request_member_id();
$fn$;
revoke all on function public.kos_vanpool_me() from public, anon;
grant execute on function public.kos_vanpool_me() to authenticated;

create or replace function public.kos_vanpool_seats_taken(p_vanpool uuid, p_skip uuid default null)
returns integer
language sql
stable
security definer
set search_path to 'public'
as $fn$
  select coalesce(sum(r.seats), 0)::int
  from public.vanpool_reservations r
  where r.vanpool_id = p_vanpool
    and r.status in ('reserved', 'paid')
    and coalesce(r.is_demo, false) = false
    and r.id is distinct from p_skip;
$fn$;
revoke all on function public.kos_vanpool_seats_taken(uuid, uuid) from public, anon;

create or replace function public.kos_vanpool_member_name(p_member uuid)
returns text
language sql
stable
security definer
set search_path to 'public'
as $fn$
  select nullif(btrim(coalesce(m.first_name, '') || ' ' || coalesce(m.last_name, '')), '')
  from public.members m where m.id = p_member;
$fn$;
revoke all on function public.kos_vanpool_member_name(uuid) from public, anon;

-- ---------------------------------------------------------------------------
-- 3) Triggers
-- ---------------------------------------------------------------------------

-- Seats can never pass capacity. Runs for every writer, the webhook included.
create or replace function public.kos_vanpool_guard_seats()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $fn$
declare
  v_cap integer;
  v_taken integer;
begin
  if new.status not in ('reserved', 'paid') or coalesce(new.is_demo, false) then
    return new;
  end if;
  if coalesce(new.seats, 0) < 1 then
    raise exception 'Choose at least 1 seat.' using errcode = 'check_violation';
  end if;
  select v.capacity into v_cap from public.vanpools v where v.id = new.vanpool_id for update;
  if not found then
    raise exception 'That van was not found.' using errcode = 'foreign_key_violation';
  end if;
  v_taken := public.kos_vanpool_seats_taken(new.vanpool_id, new.id);
  if v_taken + new.seats > coalesce(v_cap, 0) then
    raise exception 'This van is full. % of % seats are taken.', v_taken, coalesce(v_cap, 0)
      using errcode = 'P0001', hint = 'vanpool_full';
  end if;
  return new;
end;
$fn$;
revoke all on function public.kos_vanpool_guard_seats() from public;

drop trigger if exists kos_vanpool_guard_seats on public.vanpool_reservations;
create trigger kos_vanpool_guard_seats
  before insert or update of seats, status, vanpool_id, is_demo
  on public.vanpool_reservations
  for each row execute function public.kos_vanpool_guard_seats();

-- Capacity can not drop below seats already sold.
create or replace function public.kos_vanpool_guard_capacity()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $fn$
declare
  v_taken integer;
begin
  if tg_op = 'UPDATE' and new.capacity is distinct from old.capacity then
    v_taken := public.kos_vanpool_seats_taken(new.id, null);
    if coalesce(new.capacity, 0) < v_taken then
      raise exception 'Capacity can not be lower than the % seats already taken.', v_taken;
    end if;
  end if;
  new.updated_at := now();
  return new;
end;
$fn$;
revoke all on function public.kos_vanpool_guard_capacity() from public;

drop trigger if exists kos_vanpool_guard_capacity on public.vanpools;
create trigger kos_vanpool_guard_capacity
  before insert or update on public.vanpools
  for each row execute function public.kos_vanpool_guard_capacity();

-- A van's link is its own: not another van's (unique index) and not an event's.
create or replace function public.kos_vanpool_guard_payment_url()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $fn$
begin
  new.payment_url := nullif(btrim(coalesce(new.payment_url, '')), '');
  if new.payment_url is not null and exists (
    select 1 from public.events e
    where public.kos_ticket_url_key(e.ticket_payment_url) = public.kos_ticket_url_key(new.payment_url)
  ) then
    raise exception 'That Zeffy link is already an event ticket link. Each van needs its own campaign.';
  end if;
  return new;
end;
$fn$;
revoke all on function public.kos_vanpool_guard_payment_url() from public;

drop trigger if exists kos_vanpool_guard_payment_url on public.vanpools;
create trigger kos_vanpool_guard_payment_url
  before insert or update of payment_url on public.vanpools
  for each row execute function public.kos_vanpool_guard_payment_url();

create or replace function public.kos_event_guard_vanpool_url()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $fn$
begin
  if nullif(btrim(coalesce(new.ticket_payment_url, '')), '') is not null and exists (
    select 1 from public.vanpools v
    where public.kos_ticket_url_key(v.payment_url) = public.kos_ticket_url_key(new.ticket_payment_url)
  ) then
    raise exception 'That Zeffy link belongs to a van pool. Each event needs its own campaign.';
  end if;
  return new;
end;
$fn$;
revoke all on function public.kos_event_guard_vanpool_url() from public;

drop trigger if exists kos_event_guard_vanpool_url on public.events;
create trigger kos_event_guard_vanpool_url
  before insert or update of ticket_payment_url on public.events
  for each row execute function public.kos_event_guard_vanpool_url();

-- Members can not mark their own seat paid or change payment fields.
create or replace function public.kos_vanpool_guard_member_write()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $fn$
declare
  v_me uuid;
begin
  -- Service role (the Zeffy webhook) and officers write freely.
  if auth.uid() is null or public.kos_vanpool_is_officer() then
    new.updated_at := now();
    return new;
  end if;
  v_me := public.kos_vanpool_me();
  if v_me is null then
    raise exception 'You are not on the krewe roster yet.';
  end if;
  if tg_op = 'INSERT' then
    new.member_id := v_me;
    new.paid := false;
    new.payment_id := null;
    new.payment_reference := null;
    new.amount_cents := null;
    if new.status not in ('reserved') then new.status := 'reserved'; end if;
    if not exists (select 1 from public.vanpools v where v.id = new.vanpool_id and v.status = 'open') then
      raise exception 'That van is not open for seats.';
    end if;
    if exists (select 1 from public.vanpools v where v.id = new.vanpool_id and coalesce(v.price_cents, 0) > 0) then
      raise exception 'Seats on this van are sold on Zeffy. Use the Buy a seat on Zeffy button.';
    end if;
  else
    if not old.paid and new.seats > old.seats and exists (
      select 1 from public.vanpools v where v.id = new.vanpool_id
         and (v.status <> 'open' or coalesce(v.price_cents, 0) > 0)) then
      raise exception 'Seats on this van are sold on Zeffy. Use the Buy a seat on Zeffy button.';
    end if;
    if new.paid is distinct from old.paid
       or new.payment_id is distinct from old.payment_id
       or new.payment_reference is distinct from old.payment_reference
       or new.amount_cents is distinct from old.amount_cents
       or new.member_id is distinct from old.member_id
       or new.vanpool_id is distinct from old.vanpool_id
       or (new.status is distinct from old.status and new.status not in ('cancelled'))
       or (old.paid and new.seats is distinct from old.seats) then
      raise exception 'Only an officer can change a paid seat. Ask an officer for help.';
    end if;
  end if;
  new.updated_at := now();
  return new;
end;
$fn$;
revoke all on function public.kos_vanpool_guard_member_write() from public;

drop trigger if exists kos_vanpool_guard_member_write on public.vanpool_reservations;
create trigger kos_vanpool_guard_member_write
  before insert or update on public.vanpool_reservations
  for each row execute function public.kos_vanpool_guard_member_write();

-- A confirmed driver on a priority van gets one pending 60 Clover request.
create or replace function public.kos_vanpool_driver_clover()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $fn$
declare
  v_req uuid;
  v_event text;
  v_label constant text := 'Priority shift bonus (officers flag hard-to-fill spots like security or float duty)';
begin
  -- Driver changed or priority turned off: withdraw a request nobody decided yet.
  if tg_op = 'UPDATE' and old.driver_clover_request_id is not null
     and (new.driver_member_id is distinct from old.driver_member_id or not new.priority_driver) then
    update public.clover_requests
       set status = 'denied',
           decided_at = now(),
           decided_by = auth.uid(),
           decision_note = 'Van pool driver changed before approval.'
     where id = old.driver_clover_request_id and status = 'pending';
    update public.vanpools set driver_clover_request_id = null where id = new.id;
    new.driver_clover_request_id := null;
  end if;

  if new.driver_member_id is null or not new.priority_driver then
    return new;
  end if;
  if new.driver_clover_request_id is not null then
    return new;
  end if;

  select e.name into v_event from public.events e where e.id = new.event_id;

  insert into public.clover_requests (
    member_id, activity_code, activity_label, clovers, event_name, notes, season_year
  ) values (
    new.driver_member_id,
    'volunteer_priority',
    v_label,
    60,
    left(coalesce(nullif(btrim(coalesce(v_event, new.event, '')), ''), new.van_name), 120),
    left('Van pool driver: ' || coalesce(new.van_name, 'van')
      || '. Approve after the drive is done.', 400),
    public.craic_season_year(coalesce(new.departure_at, now()))
  )
  returning id into v_req;

  update public.vanpools set driver_clover_request_id = v_req where id = new.id;
  return new;
end;
$fn$;
revoke all on function public.kos_vanpool_driver_clover() from public;

drop trigger if exists kos_vanpool_driver_clover on public.vanpools;
create trigger kos_vanpool_driver_clover
  after insert or update of driver_member_id, priority_driver on public.vanpools
  for each row execute function public.kos_vanpool_driver_clover();

-- ---------------------------------------------------------------------------
-- 4) Row level security
-- ---------------------------------------------------------------------------
alter table public.vanpools enable row level security;
alter table public.vanpool_reservations enable row level security;

revoke all on public.vanpools from anon;
revoke all on public.vanpool_reservations from anon;
grant select, insert, update, delete on public.vanpools to authenticated;
grant select, insert, update, delete on public.vanpool_reservations to authenticated;

drop policy if exists vanpools_member_read on public.vanpools;
drop policy if exists vanpools_officer_write on public.vanpools;
create policy vanpools_member_read on public.vanpools
  for select to authenticated
  using (status <> 'draft' or public.kos_vanpool_is_officer());
create policy vanpools_officer_write on public.vanpools
  for all to authenticated
  using (public.kos_vanpool_is_officer())
  with check (public.kos_vanpool_is_officer());

drop policy if exists vanpool_reservation_member_access on public.vanpool_reservations;
drop policy if exists vanpool_reservations_own_select on public.vanpool_reservations;
drop policy if exists vanpool_reservations_own_insert on public.vanpool_reservations;
drop policy if exists vanpool_reservations_own_update on public.vanpool_reservations;
drop policy if exists vanpool_reservations_own_delete on public.vanpool_reservations;
drop policy if exists vanpool_reservations_officer_all on public.vanpool_reservations;

create policy vanpool_reservations_own_select on public.vanpool_reservations
  for select to authenticated
  using (member_id is not null and member_id = public.kos_vanpool_me());
create policy vanpool_reservations_own_insert on public.vanpool_reservations
  for insert to authenticated
  with check (member_id is not null and member_id = public.kos_vanpool_me());
create policy vanpool_reservations_own_update on public.vanpool_reservations
  for update to authenticated
  using (member_id is not null and member_id = public.kos_vanpool_me())
  with check (member_id is not null and member_id = public.kos_vanpool_me());
create policy vanpool_reservations_own_delete on public.vanpool_reservations
  for delete to authenticated
  using (member_id is not null and member_id = public.kos_vanpool_me() and not paid);
create policy vanpool_reservations_officer_all on public.vanpool_reservations
  for all to authenticated
  using (public.kos_vanpool_is_officer())
  with check (public.kos_vanpool_is_officer());

-- ---------------------------------------------------------------------------
-- 5) Member RPCs
-- ---------------------------------------------------------------------------
create or replace function public.member_vanpools()
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $fn$
declare
  v_me uuid := public.kos_vanpool_me();
begin
  if auth.uid() is null then
    return jsonb_build_object('ok', false, 'message', 'Sign in to see van pools.', 'vans', '[]'::jsonb);
  end if;
  return jsonb_build_object(
    'ok', true,
    'vans', coalesce((
      select jsonb_agg(row_to_json(x)::jsonb order by x.departure_at nulls last, x.van_name)
      from (
        select
          v.id, v.van_name,
          coalesce(e.name, v.event) as event_name,
          v.event_id, v.departure_at, v.pickup_location, v.price_cents,
          case when v.status = 'open' and coalesce(v.price_cents, 0) > 0 then v.payment_url else null end as payment_url,
          (coalesce(v.price_cents, 0) = 0) as is_free,
          v.capacity, v.status, v.notes, v.priority_driver,
          public.kos_vanpool_seats_taken(v.id, null) as seats_taken,
          greatest(coalesce(v.capacity, 0) - public.kos_vanpool_seats_taken(v.id, null), 0) as seats_left,
          coalesce(nullif(btrim(coalesce(v.driver_name, '')), ''),
                   public.kos_vanpool_member_name(v.driver_member_id)) as driver_display,
          (v.driver_member_id is null and nullif(btrim(coalesce(v.driver_name, '')), '') is null) as driver_needed,
          (v_me is not null and v.driver_member_id = v_me) as i_am_driver,
          coalesce((select sum(r.seats) from public.vanpool_reservations r
                     where r.vanpool_id = v.id and r.member_id = v_me and r.status = 'paid'), 0)::int as my_paid_seats,
          coalesce((select sum(r.seats) from public.vanpool_reservations r
                     where r.vanpool_id = v.id and r.member_id = v_me and r.status = 'reserved'), 0)::int as my_reserved_seats,
          (select o.status from public.vanpool_driver_offers o
            where o.vanpool_id = v.id and o.member_id = v_me
            order by o.created_at desc limit 1) as my_driver_offer
        from public.vanpools v
        left join public.events e on e.id = v.event_id
        where v.status in ('open', 'closed')
          and coalesce(v.is_demo, false) = false
          and (v.departure_at is null or v.departure_at > now() - interval '1 day')
      ) x
    ), '[]'::jsonb)
  );
end;
$fn$;
revoke all on function public.member_vanpools() from public, anon;
grant execute on function public.member_vanpools() to authenticated;

create or replace function public.member_volunteer_vanpool_driver(p_vanpool_id uuid, p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $fn$
declare
  v_me uuid := public.kos_vanpool_me();
  v_van public.vanpools%rowtype;
begin
  if v_me is null then
    return jsonb_build_object('ok', false, 'message', 'You are not on the krewe roster yet.');
  end if;
  select * into v_van from public.vanpools where id = p_vanpool_id;
  if not found or v_van.status = 'draft' then
    return jsonb_build_object('ok', false, 'message', 'That van was not found.');
  end if;
  if v_van.driver_member_id is not null or nullif(btrim(coalesce(v_van.driver_name, '')), '') is not null then
    return jsonb_build_object('ok', false, 'message', 'This van already has a driver. Thank you for offering.');
  end if;
  if exists (select 1 from public.vanpool_driver_offers o
              where o.vanpool_id = p_vanpool_id and o.member_id = v_me and o.status = 'offered') then
    return jsonb_build_object('ok', true, 'message', 'You already offered to drive. An officer will confirm.');
  end if;
  insert into public.vanpool_driver_offers (vanpool_id, member_id, note)
  values (p_vanpool_id, v_me, nullif(left(btrim(coalesce(p_note, '')), 400), ''));
  return jsonb_build_object('ok', true,
    'message', 'Thanks for offering to drive. An officer will confirm you.'
      || case when v_van.priority_driver then ' After you drive, the 60 Clover priority shift bonus goes to officers for approval.' else '' end);
end;
$fn$;
revoke all on function public.member_volunteer_vanpool_driver(uuid, text) from public, anon;
grant execute on function public.member_volunteer_vanpool_driver(uuid, text) to authenticated;

-- Free vans (price $0): members reserve straight from the Hub. The seat cap trigger
-- and the member write guard still run, so a free seat can never overbook a van.
create or replace function public.member_reserve_vanpool_seat(p_vanpool_id uuid, p_seats integer default 1)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $fn$
declare
  v_me uuid := public.kos_vanpool_me();
  v_van public.vanpools%rowtype;
  v_seats integer := coalesce(p_seats, 1);
  v_existing public.vanpool_reservations%rowtype;
  v_email text;
begin
  if auth.uid() is null or v_me is null then
    return jsonb_build_object('ok', false, 'message', 'You are not on the krewe roster yet.');
  end if;
  if v_seats < 1 or v_seats > 8 then
    return jsonb_build_object('ok', false, 'message', 'Pick 1 to 8 seats.');
  end if;
  select * into v_van from public.vanpools where id = p_vanpool_id;
  if not found or v_van.status <> 'open' then
    return jsonb_build_object('ok', false, 'message', 'That van is not open for seats.');
  end if;
  if coalesce(v_van.price_cents, 0) > 0 then
    return jsonb_build_object('ok', false, 'message', 'Seats on this van are sold on Zeffy. Use the Buy a seat on Zeffy button.');
  end if;
  select m.email into v_email from public.members m where m.id = v_me;
  select * into v_existing from public.vanpool_reservations r
   where r.vanpool_id = p_vanpool_id and r.member_id = v_me and r.status = 'reserved' and not r.paid
   order by r.created_at limit 1;
  begin
    if found then
      update public.vanpool_reservations set seats = v_seats where id = v_existing.id;
    else
      insert into public.vanpool_reservations (vanpool_id, member_id, rider_name, rider_email, seats, status, paid)
      values (p_vanpool_id, v_me, coalesce(public.kos_vanpool_member_name(v_me), 'Krewe member'), v_email, v_seats, 'reserved', false);
    end if;
  exception when raise_exception then
    return jsonb_build_object('ok', false, 'message', sqlerrm);
  end;
  return jsonb_build_object('ok', true,
    'message', 'Your ' || case when v_seats = 1 then 'seat is' else v_seats || ' seats are' end || ' reserved. See you at pickup.');
end;
$fn$;
revoke all on function public.member_reserve_vanpool_seat(uuid, integer) from public, anon;
grant execute on function public.member_reserve_vanpool_seat(uuid, integer) to authenticated;

create or replace function public.member_cancel_vanpool_seat(p_vanpool_id uuid)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $fn$
declare
  v_me uuid := public.kos_vanpool_me();
begin
  update public.vanpool_reservations
     set status = 'cancelled'
   where vanpool_id = p_vanpool_id and member_id = v_me and status = 'reserved' and not paid;
  if not found then
    return jsonb_build_object('ok', false, 'message', 'You have no free seat to cancel on this van. Paid seats are refunded by an officer.');
  end if;
  return jsonb_build_object('ok', true, 'message', 'Your seat was cancelled. It is open for another member.');
end;
$fn$;
revoke all on function public.member_cancel_vanpool_seat(uuid) from public, anon;
grant execute on function public.member_cancel_vanpool_seat(uuid) to authenticated;

create or replace function public.member_withdraw_vanpool_driver(p_vanpool_id uuid)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $fn$
declare
  v_me uuid := public.kos_vanpool_me();
begin
  update public.vanpool_driver_offers
     set status = 'withdrawn', decided_at = now()
   where vanpool_id = p_vanpool_id and member_id = v_me and status = 'offered';
  if not found then
    return jsonb_build_object('ok', false, 'message', 'No open offer to withdraw.');
  end if;
  return jsonb_build_object('ok', true, 'message', 'Your offer to drive was withdrawn.');
end;
$fn$;
revoke all on function public.member_withdraw_vanpool_driver(uuid) from public, anon;
grant execute on function public.member_withdraw_vanpool_driver(uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- 6) Officer RPCs
-- ---------------------------------------------------------------------------
create or replace function public.officer_vanpools()
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $fn$
begin
  if not public.kos_vanpool_is_officer() then
    return jsonb_build_object('ok', false, 'message', 'Officers only.');
  end if;
  return jsonb_build_object(
    'ok', true,
    'vans', coalesce((
      select jsonb_agg(row_to_json(x)::jsonb order by x.departure_at nulls last, x.van_name)
      from (
        select
          v.id, v.van_name, v.event, v.event_id, coalesce(e.name, v.event) as event_name,
          v.departure_at, v.departure, v.pickup_location, v.capacity, v.price_cents, v.payment_url,
          v.status, v.notes, v.priority_driver, v.driver_member_id, v.driver_name,
          coalesce(nullif(btrim(coalesce(v.driver_name, '')), ''),
                   public.kos_vanpool_member_name(v.driver_member_id)) as driver_display,
          v.driver_clover_request_id,
          (select c.status from public.clover_requests c where c.id = v.driver_clover_request_id) as driver_clover_status,
          public.kos_vanpool_seats_taken(v.id, null) as seats_taken,
          coalesce((select sum(r.seats) from public.vanpool_reservations r
                     where r.vanpool_id = v.id and r.status = 'paid'), 0)::int as seats_paid,
          coalesce((select jsonb_agg(jsonb_build_object(
              'id', r.id, 'member_id', r.member_id,
              'rider_name', coalesce(public.kos_vanpool_member_name(r.member_id), r.rider_name),
              'rider_email', r.rider_email, 'seats', r.seats, 'paid', r.paid, 'status', r.status,
              'amount_cents', r.amount_cents, 'payment_reference', r.payment_reference,
              'created_at', r.created_at) order by r.created_at)
            from public.vanpool_reservations r
            where r.vanpool_id = v.id and coalesce(r.is_demo, false) = false), '[]'::jsonb) as riders,
          coalesce((select jsonb_agg(jsonb_build_object(
              'id', o.id, 'member_id', o.member_id,
              'member_name', public.kos_vanpool_member_name(o.member_id),
              'status', o.status, 'note', o.note, 'created_at', o.created_at) order by o.created_at)
            from public.vanpool_driver_offers o
            where o.vanpool_id = v.id and o.status = 'offered'), '[]'::jsonb) as driver_offers
        from public.vanpools v
        left join public.events e on e.id = v.event_id
        where coalesce(v.is_demo, false) = false
      ) x
    ), '[]'::jsonb),
    'exceptions', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', x.id, 'payment_id', x.payment_id, 'vanpool_id', x.vanpool_id,
        'van_name', v.van_name, 'payer_name', x.payer_name, 'payer_email', x.payer_email,
        'seats', x.seats, 'amount_cents', x.amount_cents, 'reason', x.reason,
        'created_at', x.created_at) order by x.created_at)
      from public.vanpool_payment_exceptions x
      left join public.vanpools v on v.id = x.vanpool_id
      where x.status = 'open'
    ), '[]'::jsonb),
    'events', coalesce((
      select jsonb_agg(jsonb_build_object('id', e.id, 'name', e.name, 'start_time', e.start_time,
               'event_type', e.event_type) order by e.start_time)
      from public.events e
      where coalesce(e.source, 'krewe') = 'krewe'
        and coalesce(e.status, 'published') <> 'cancelled'
        and e.start_time > now() - interval '1 day'
    ), '[]'::jsonb),
    'members', coalesce((
      select jsonb_agg(jsonb_build_object('id', m.id,
               'name', btrim(coalesce(m.first_name, '') || ' ' || coalesce(m.last_name, '')))
             order by m.first_name, m.last_name)
      from public.members m
      where m.merged_into is null
        and lower(coalesce(m.membership_status, '')) in ('active', 'lapsed', 'pending-renewal')
        and nullif(btrim(coalesce(m.first_name, '') || coalesce(m.last_name, '')), '') is not null
    ), '[]'::jsonb)
  );
end;
$fn$;
revoke all on function public.officer_vanpools() from public, anon;
grant execute on function public.officer_vanpools() to authenticated;

-- Save a van (insert when id is empty). Status is set with officer_set_vanpool_status.
create or replace function public.officer_save_vanpool(p jsonb)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $fn$
declare
  v_id uuid := nullif(p->>'id', '')::uuid;
  v_name text := nullif(btrim(coalesce(p->>'van_name', '')), '');
  v_cap integer;
  v_price integer;
  v_departure timestamptz;
  v_event uuid;
  v_url text := nullif(btrim(coalesce(p->>'payment_url', '')), '');
  v_driver uuid;
  v_row public.vanpools%rowtype;
  v_old public.vanpools%rowtype;
  v_taken integer := 0;
  v_paid_seats integer := 0;
  v_free_seats integer := 0;
  v_note text := '';
begin
  if not public.kos_vanpool_is_officer() then
    return jsonb_build_object('ok', false, 'message', 'Officers only.');
  end if;
  if v_name is null then
    return jsonb_build_object('ok', false, 'message', 'Give the van a name.');
  end if;
  begin
    v_cap := coalesce(nullif(p->>'capacity', '')::integer, 30);
    v_price := coalesce(nullif(p->>'price_cents', '')::integer, 1000);
    v_departure := nullif(p->>'departure_at', '')::timestamptz;
    v_event := nullif(p->>'event_id', '')::uuid;
    v_driver := nullif(p->>'driver_member_id', '')::uuid;
  exception when others then
    return jsonb_build_object('ok', false, 'message', 'Check the capacity, price, departure, event, and driver.');
  end;
  if v_cap < 1 or v_cap > 60 then
    return jsonb_build_object('ok', false, 'message', 'Capacity must be 1 to 60 seats.');
  end if;
  if v_price < 0 then
    return jsonb_build_object('ok', false, 'message', 'Price must be zero or more.');
  end if;
  if v_url is not null and v_url !~* '^https://(www\.)?zeffy\.com/' then
    return jsonb_build_object('ok', false, 'message', 'Paste the van''s own Zeffy campaign link (https://www.zeffy.com/...).');
  end if;

  -- Capacity can change at any time, but never below the seats already taken.
  if v_id is not null then
    select * into v_old from public.vanpools where id = v_id;
    if found then
      v_taken := public.kos_vanpool_seats_taken(v_id, null);
      if v_cap < v_taken then
        return jsonb_build_object('ok', false, 'code', 'capacity_below_taken', 'seats_taken', v_taken,
          'message', 'This van already has ' || v_taken || ' seats taken. Capacity can not go below '
            || v_taken || '. Cancel or move riders first if you need fewer seats.');
      end if;
      select coalesce(sum(r.seats) filter (where r.status = 'paid'), 0)::int,
             coalesce(sum(r.seats) filter (where r.status = 'reserved'), 0)::int
        into v_paid_seats, v_free_seats
        from public.vanpool_reservations r where r.vanpool_id = v_id;
      -- Paid to free: paid seats always stay. Free to paid: seats already reserved stay.
      if coalesce(v_old.price_cents, 0) > 0 and v_price = 0 and v_paid_seats > 0 then
        v_note := ' The ' || v_paid_seats || ' paid seats stay on the van. Turn off the Zeffy campaign so no one pays after this.';
      elsif coalesce(v_old.price_cents, 0) = 0 and v_price > 0 and v_free_seats > 0 then
        v_note := ' The ' || v_free_seats || ' free seats reserved earlier stay on the van. New seats are sold on Zeffy.';
      end if;
    end if;
  end if;

  begin
    if v_id is null then
      insert into public.vanpools (
        van_name, event, event_id, capacity, departure, departure_at, pickup_location,
        price_cents, payment_url, notes, driver_member_id, driver_name, priority_driver, status
      ) values (
        v_name,
        (select e.name from public.events e where e.id = v_event),
        v_event, v_cap,
        null, v_departure,
        nullif(btrim(coalesce(p->>'pickup_location', '')), ''),
        v_price, v_url,
        nullif(btrim(coalesce(p->>'notes', '')), ''),
        v_driver,
        nullif(btrim(coalesce(p->>'driver_name', '')), ''),
        coalesce((p->>'priority_driver')::boolean, true),
        'draft'
      )
      returning * into v_row;
    else
      update public.vanpools v set
        van_name = v_name,
        event_id = v_event,
        event = (select e.name from public.events e where e.id = v_event),
        capacity = v_cap,
        departure_at = v_departure,
        pickup_location = nullif(btrim(coalesce(p->>'pickup_location', '')), ''),
        price_cents = v_price,
        payment_url = v_url,
        notes = nullif(btrim(coalesce(p->>'notes', '')), ''),
        driver_member_id = case when p ? 'driver_member_id' then v_driver else v.driver_member_id end,
        driver_name = case when p ? 'driver_name' then nullif(btrim(coalesce(p->>'driver_name', '')), '') else v.driver_name end,
        priority_driver = coalesce((p->>'priority_driver')::boolean, v.priority_driver)
      where v.id = v_id
      returning * into v_row;
      if not found then
        return jsonb_build_object('ok', false, 'message', 'That van was not found.');
      end if;
    end if;
  exception
    when unique_violation then
      return jsonb_build_object('ok', false, 'message', 'Another van already uses that Zeffy link. Each van needs its own campaign.');
    when check_violation then
      return jsonb_build_object('ok', false, 'message', 'An open van needs a price, departure, pickup location, and seats, and a paid van needs its own Zeffy link. Close it first to clear one.');
    when raise_exception then
      return jsonb_build_object('ok', false, 'message', sqlerrm);
  end;

  if v_row.driver_member_id is not null then
    update public.vanpool_driver_offers
       set status = case when member_id = v_row.driver_member_id then 'confirmed' else status end,
           decided_at = now(), decided_by = auth.uid()
     where vanpool_id = v_row.id and status = 'offered' and member_id = v_row.driver_member_id;
  end if;

  return jsonb_build_object('ok', true, 'vanpool', to_jsonb(v_row), 'message', 'Van saved.' || v_note);
end;
$fn$;
revoke all on function public.officer_save_vanpool(jsonb) from public, anon;
grant execute on function public.officer_save_vanpool(jsonb) to authenticated;

create or replace function public.officer_set_vanpool_status(p_id uuid, p_status text)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $fn$
declare
  v_van public.vanpools%rowtype;
begin
  if not public.kos_vanpool_is_officer() then
    return jsonb_build_object('ok', false, 'message', 'Officers only.');
  end if;
  if p_status not in ('draft', 'open', 'closed') then
    return jsonb_build_object('ok', false, 'message', 'Status must be draft, open, or closed.');
  end if;
  select * into v_van from public.vanpools where id = p_id for update;
  if not found then
    return jsonb_build_object('ok', false, 'message', 'That van was not found.');
  end if;
  if p_status = 'open' then
    if coalesce(v_van.price_cents, 0) > 0 and v_van.payment_url is null then
      return jsonb_build_object('ok', false, 'message', 'Add this van''s own Zeffy campaign link before opening it, or set the price to $0 for a free van.');
    end if;
    if v_van.departure_at is null or nullif(btrim(coalesce(v_van.pickup_location, '')), '') is null then
      return jsonb_build_object('ok', false, 'message', 'Add the departure time and pickup location before opening it.');
    end if;
    if v_van.price_cents is null then
      return jsonb_build_object('ok', false, 'message', 'Add the seat price before opening it.');
    end if;
  end if;
  update public.vanpools set status = p_status where id = p_id returning * into v_van;
  return jsonb_build_object('ok', true, 'vanpool', to_jsonb(v_van));
end;
$fn$;
revoke all on function public.officer_set_vanpool_status(uuid, text) from public, anon;
grant execute on function public.officer_set_vanpool_status(uuid, text) to authenticated;

create or replace function public.officer_delete_vanpool(p_id uuid)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $fn$
begin
  if not public.kos_vanpool_is_officer() then
    return jsonb_build_object('ok', false, 'message', 'Officers only.');
  end if;
  if exists (select 1 from public.vanpool_reservations r
              where r.vanpool_id = p_id and (r.paid or r.status = 'paid')) then
    return jsonb_build_object('ok', false,
      'message', 'This van has paid riders. Close it instead, or refund and cancel those seats first.');
  end if;
  delete from public.vanpools where id = p_id;
  if not found then
    return jsonb_build_object('ok', false, 'message', 'That van was not found.');
  end if;
  return jsonb_build_object('ok', true);
end;
$fn$;
revoke all on function public.officer_delete_vanpool(uuid) from public, anon;
grant execute on function public.officer_delete_vanpool(uuid) to authenticated;

-- Set or clear the driver. A member id is a confirmed driver.
create or replace function public.officer_set_vanpool_driver(p_id uuid, p_member_id uuid default null, p_driver_name text default null)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $fn$
declare
  v_van public.vanpools%rowtype;
begin
  if not public.kos_vanpool_is_officer() then
    return jsonb_build_object('ok', false, 'message', 'Officers only.');
  end if;
  update public.vanpools
     set driver_member_id = p_member_id,
         driver_name = case when p_member_id is null then nullif(btrim(coalesce(p_driver_name, '')), '') else null end
   where id = p_id
  returning * into v_van;
  if not found then
    return jsonb_build_object('ok', false, 'message', 'That van was not found.');
  end if;
  if p_member_id is not null then
    update public.vanpool_driver_offers
       set status = case when member_id = p_member_id then 'confirmed' else 'declined' end,
           decided_at = now(), decided_by = auth.uid()
     where vanpool_id = p_id and status = 'offered';
  end if;
  return jsonb_build_object('ok', true, 'vanpool', to_jsonb(v_van),
    'clover_request_id', v_van.driver_clover_request_id);
end;
$fn$;
revoke all on function public.officer_set_vanpool_driver(uuid, uuid, text) from public, anon;
grant execute on function public.officer_set_vanpool_driver(uuid, uuid, text) to authenticated;

create or replace function public.officer_decide_vanpool_driver_offer(p_offer_id uuid, p_confirm boolean)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $fn$
declare
  v_offer public.vanpool_driver_offers%rowtype;
begin
  if not public.kos_vanpool_is_officer() then
    return jsonb_build_object('ok', false, 'message', 'Officers only.');
  end if;
  select * into v_offer from public.vanpool_driver_offers where id = p_offer_id and status = 'offered' for update;
  if not found then
    return jsonb_build_object('ok', false, 'message', 'That offer was not found or is already decided.');
  end if;
  if coalesce(p_confirm, false) then
    return public.officer_set_vanpool_driver(v_offer.vanpool_id, v_offer.member_id, null);
  end if;
  update public.vanpool_driver_offers
     set status = 'declined', decided_at = now(), decided_by = auth.uid()
   where id = p_offer_id;
  return jsonb_build_object('ok', true);
end;
$fn$;
revoke all on function public.officer_decide_vanpool_driver_offer(uuid, boolean) from public, anon;
grant execute on function public.officer_decide_vanpool_driver_offer(uuid, boolean) to authenticated;

create or replace function public.officer_vanpool_resolve_exception(p_id uuid, p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $fn$
begin
  if not public.kos_vanpool_is_officer() then
    return jsonb_build_object('ok', false, 'message', 'Officers only.');
  end if;
  update public.vanpool_payment_exceptions
     set status = 'resolved', resolved_at = now(), resolved_by = auth.uid(),
         note = nullif(left(btrim(coalesce(p_note, '')), 400), '')
   where id = p_id and status = 'open';
  if not found then
    return jsonb_build_object('ok', false, 'message', 'That exception was not found or is already resolved.');
  end if;
  return jsonb_build_object('ok', true);
end;
$fn$;
revoke all on function public.officer_vanpool_resolve_exception(uuid, text) from public, anon;
grant execute on function public.officer_vanpool_resolve_exception(uuid, text) to authenticated;

-- ---------------------------------------------------------------------------
-- 7) Zeffy payment matching
-- ---------------------------------------------------------------------------

-- The van whose own campaign this payment came from: campaign URL first, then slug.
create or replace function public.kos_find_vanpool_for_payment(p jsonb)
returns uuid
language plpgsql
stable
security definer
set search_path to 'public'
as $fn$
declare
  v_id uuid;
  v_key text := public.kos_ticket_url_key(p->>'campaign_url');
  v_slug text := nullif(lower(btrim(coalesce(p->>'campaign_slug', ''))), '');
begin
  if nullif(p->>'vanpool_id', '') is not null then
    select id into v_id from public.vanpools where id = (p->>'vanpool_id')::uuid;
    return v_id;
  end if;
  if v_key is not null then
    select v.id into v_id
    from public.vanpools v
    where v.payment_url is not null
      and public.kos_ticket_url_key(v.payment_url) = v_key
    limit 1;
    if v_id is not null then return v_id; end if;
  end if;
  if v_slug is not null and length(v_slug) >= 4 then
    select v.id into v_id
    from public.vanpools v
    where v.payment_url is not null
      and (
        public.kos_ticket_url_key(v.payment_url) like '%/' || v_slug
        or public.kos_ticket_url_key(v.payment_url) like '%/' || v_slug || '/%'
      )
    order by v.created_at desc
    limit 1;
  end if;
  return v_id;
end;
$fn$;
revoke all on function public.kos_find_vanpool_for_payment(jsonb) from public, anon, authenticated;

-- Book paid seats for one van payment. Idempotent per payment row.
create or replace function public.kos_claim_vanpool_seats_from_payment(p_payment_id uuid, p jsonb, p_member uuid default null)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $fn$
declare
  v_van public.vanpools%rowtype;
  v_vid uuid;
  v_seats integer;
  v_left integer;
  v_res uuid;
  v_email text := nullif(lower(btrim(coalesce(p->>'payer_email', ''))), '');
  v_name text := nullif(btrim(coalesce(p->>'payer_name', '')), '');
  v_amount integer := nullif(p->>'amount_cents', '')::integer;
  v_reason text;
begin
  v_vid := public.kos_find_vanpool_for_payment(p);
  if v_vid is null or p_payment_id is null then
    return null;
  end if;

  select id into v_res from public.vanpool_reservations where payment_id = p_payment_id;
  if v_res is not null then
    return jsonb_build_object('ok', true, 'vanpool_id', v_vid, 'reservation_id', v_res, 'duplicate', true);
  end if;
  if exists (select 1 from public.vanpool_payment_exceptions where payment_id = p_payment_id) then
    return jsonb_build_object('ok', false, 'vanpool_id', v_vid, 'reason', 'exception_already_open', 'duplicate', true);
  end if;

  v_seats := greatest(
    coalesce(nullif(p->>'admission_qty', '')::integer, 0),
    0
  );
  if v_seats < 1 then
    v_seats := greatest(coalesce(nullif(p->>'ticket_count', '')::integer, 1), 1);
  end if;

  select * into v_van from public.vanpools where id = v_vid for update;
  v_left := greatest(coalesce(v_van.capacity, 0) - public.kos_vanpool_seats_taken(v_vid, null), 0);

  if v_van.status <> 'open' then
    v_reason := 'van_not_open';
  elsif v_seats > v_left then
    v_reason := 'van_full';
  end if;

  if v_reason is null then
    begin
      insert into public.vanpool_reservations (
        vanpool_id, member_id, rider_name, rider_email, seats,
        paid, status, payment_id, payment_reference, amount_cents
      ) values (
        v_vid, p_member,
        coalesce(public.kos_vanpool_member_name(p_member), v_name, v_email, 'Zeffy buyer'),
        v_email, v_seats,
        true, 'paid', p_payment_id,
        nullif(btrim(coalesce(p->>'provider_payment_id', '')), ''),
        v_amount
      )
      returning id into v_res;
    exception when others then
      -- The seat cap trigger said no (a race for the last seat). Never overbook.
      v_reason := 'van_full';
    end;
  end if;

  if v_reason is not null then
    insert into public.vanpool_payment_exceptions (
      payment_id, vanpool_id, member_id, payer_name, payer_email, seats, amount_cents, reason
    ) values (
      p_payment_id, v_vid, p_member, v_name, v_email, v_seats, v_amount, v_reason
    )
    on conflict (payment_id) do nothing;
    return jsonb_build_object('ok', false, 'vanpool_id', v_vid, 'reason', v_reason,
      'seats', v_seats, 'seats_left', v_left);
  end if;

  return jsonb_build_object('ok', true, 'vanpool_id', v_vid, 'reservation_id', v_res,
    'seats', v_seats, 'member_matched', p_member is not null);
end;
$fn$;
revoke all on function public.kos_claim_vanpool_seats_from_payment(uuid, jsonb, uuid) from public, anon, authenticated;

-- Live definition plus the first VANPOOL check. A van payment is never an event payment.
CREATE OR REPLACE FUNCTION public.kos_find_event_for_payment(p jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_id uuid;
  v_slug text := nullif(lower(btrim(coalesce(p->>'campaign_slug', ''))), '');
  v_desc_key text := public.kos_normalize_event_key(p->>'description');
begin
  if nullif(p->>'event_id', '') is not null then
    return (p->>'event_id')::uuid;
  end if;

  -- VANPOOL: a payment from a van's own campaign does not match any event.
  if public.kos_find_vanpool_for_payment(p) is not null then
    return null;
  end if;

  if v_slug is not null then
    select e.id into v_id
    from public.events e
    where e.source = 'krewe'
      and coalesce(e.ticket_payment_url, '') ilike '%' || v_slug || '%'
    order by e.start_time desc nulls last
    limit 1;
    if v_id is not null then return v_id; end if;
  end if;

  if v_desc_key is not null then
    select e.id into v_id
    from public.events e
    where e.source = 'krewe'
      and public.kos_normalize_event_key(e.name) = v_desc_key
    order by e.start_time desc nulls last
    limit 1;
    if v_id is not null then return v_id; end if;

    select e.id into v_id
    from public.events e
    where e.source = 'krewe'
      and (
        public.kos_normalize_event_key(e.name) like '%' || v_desc_key || '%'
        or v_desc_key like '%' || public.kos_normalize_event_key(e.name) || '%'
      )
    order by e.start_time desc nulls last
    limit 1;
  end if;

  return v_id;
end;
$function$;

-- Live definition read on 2026-12-17 plus the lines marked VANPOOL.
CREATE OR REPLACE FUNCTION public.kos_record_payment(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_member uuid;
  v_id uuid;
  v_kind text;
  v_year integer;
  v_event uuid;
  v_emails text[] := '{}';
  v_email text;
  v_matched uuid[] := '{}';
  v_mid uuid;
  v_ticket_count int;
  v_rsvp_results jsonb := '[]'::jsonb;
  v_rsvp jsonb;
  v_i int := 0;
  v_guests int := 0;
  v_amount int;
  v_share int;
  v_duplicate boolean := false;
  v_raffle_qty int := 0;
  v_admission_qty int := 0;
  v_raffle uuid;
  v_raffle_result jsonb;
  v_locker_size text;
  v_locker jsonb;
  v_existing uuid;
  v_holders jsonb := '[]'::jsonb;
  v_holder jsonb;
  v_holder_email text;
  v_holder_cents integer;
  v_target uuid;
  v_dup_of uuid;
  v_seen uuid[] := '{}';
  v_pay_id text;
  v_status text;
  v_level text;
  v_quote jsonb;
  v_std numeric;
  v_dollars numeric;
  v_charge numeric;
  v_url text;
  v_dues_id uuid;
  v_dues_paid boolean;
  v_dues_waiver text;
  v_dues_amount numeric;
  v_action text;
  v_activated boolean := false;
  v_dues_results jsonb := '[]'::jsonb;
  v_vanpool jsonb; -- VANPOOL
begin
  v_kind := coalesce(p->>'product_kind', 'other');
  if v_kind not in ('store', 'event', 'dues', 'donation', 'raffle', 'background_check', 'other') then
    v_kind := 'other';
  end if;
  v_year := coalesce(
    nullif(p->>'membership_year', '')::integer,
    public.kos_dues_season_year()
  );
  v_amount := coalesce((p->>'amount_cents')::integer, 0);
  v_locker_size := public.kos_locker_payment_size(p);
  v_pay_id := nullif(btrim(coalesce(p->>'provider_payment_id', p->>'provider_event_id', '')), '');

  if coalesce(p->>'payer_email', '') <> '' then
    v_emails := array_append(v_emails, lower(btrim(p->>'payer_email')));
  end if;
  if jsonb_typeof(p->'payer_emails') = 'array' then
    for v_email in
      select lower(btrim(x))
      from jsonb_array_elements_text(p->'payer_emails') as t(x)
      where position('@' in x) > 0
    loop
      if not (v_email = any (v_emails)) then
        v_emails := array_append(v_emails, v_email);
      end if;
    end loop;
  end if;
  if jsonb_typeof(p->'attendee_emails') = 'array' then
    for v_email in
      select lower(btrim(x))
      from jsonb_array_elements_text(p->'attendee_emails') as t(x)
      where position('@' in x) > 0
    loop
      if not (v_email = any (v_emails)) then
        v_emails := array_append(v_emails, v_email);
      end if;
    end loop;
  end if;

  foreach v_email in array v_emails loop
    v_mid := public.kos_match_member_by_email(v_email);
    if v_mid is not null and not (v_mid = any (v_matched)) then
      v_matched := array_append(v_matched, v_mid);
    end if;
  end loop;

  if coalesce(array_length(v_matched, 1), 0) = 0 then
    v_mid := public.kos_match_member_by_name(p->>'payer_name');
    if v_mid is not null then
      v_matched := array_append(v_matched, v_mid);
    end if;
  end if;

  v_member := case when coalesce(array_length(v_matched, 1), 0) > 0 then v_matched[1] else null end;
  v_event := public.kos_find_event_for_payment(p);
  v_raffle_qty := greatest(coalesce(nullif(p->>'raffle_qty', '')::integer, 0), 0);
  v_admission_qty := greatest(coalesce(nullif(p->>'admission_qty', '')::integer, 0), 0);
  v_ticket_count := greatest(
    coalesce(nullif(p->>'ticket_count', '')::integer, 0),
    v_admission_qty,
    0
  );
  if v_ticket_count < 1 then
    v_ticket_count := 1;
  end if;
  if v_admission_qty > 0 then
    v_ticket_count := v_admission_qty;
  elsif v_raffle_qty > 0 and v_kind = 'raffle' then
    v_ticket_count := 0;
  end if;

  -- Same Zeffy payment id is one ledger row. A later delivery with a new
  -- event id must not insert again, and must not mark dues a second time.
  v_existing := null;
  if v_pay_id is not null then
    select id into v_existing
      from public.payments
     where provider_payment_id = v_pay_id
       and provider = coalesce(p->>'provider', 'stripe')
     order by created_at
     limit 1;
  end if;

  if v_existing is not null then
    v_duplicate := true;
    v_id := v_existing;
  else
    insert into public.payments (
      provider, provider_event_id, provider_payment_id, amount_cents, currency,
      status, payer_email, payer_name, description, product_kind, member_id,
      event_id, membership_year, raw
    ) values (
      coalesce(p->>'provider', 'stripe'),
      p->>'provider_event_id',
      p->>'provider_payment_id',
      v_amount,
      coalesce(p->>'currency', 'usd'),
      coalesce(p->>'status', 'succeeded'),
      nullif(lower(btrim(coalesce(p->>'payer_email', ''))), ''),
      nullif(btrim(coalesce(p->>'payer_name', '')), ''),
      p->>'description',
      v_kind,
      v_member,
      case when v_locker_size is null then v_event else null end,
      v_year,
      p->'raw'
    )
    on conflict (provider_event_id) do nothing
    returning id into v_id;

    if v_id is null then
      v_duplicate := true;
      select id
        into v_id
        from public.payments
       where provider_event_id = p->>'provider_event_id'
       limit 1;
    end if;
  end if;

  if v_id is null then
    return jsonb_build_object('ok', false, 'reason', 'not_recorded');
  end if;

  v_locker := public.kos_claim_locker_from_payment(v_id, p);

  -- VANPOOL: paid seats on a van's own Zeffy campaign. Never an event RSVP.
  if v_locker_size is null then
    v_vanpool := public.kos_claim_vanpool_seats_from_payment(v_id, p, v_member);
  end if;

  -- Dues: each ticket holder, then the payer if that holder did not match.
  -- Runs on a duplicate delivery too. payment_recorded for this Zeffy payment
  -- id makes the second pass a no-op, including when the provider event id differs.
  if v_locker_size is null and v_kind = 'dues' then
    if jsonb_typeof(p->'ticket_holders') = 'array' then
      v_holders := p->'ticket_holders';
    end if;
    if jsonb_array_length(v_holders) = 0 then
      v_holders := jsonb_build_array(jsonb_build_object(
        'email', nullif(lower(btrim(coalesce(p->>'payer_email', ''))), ''),
        'name', nullif(btrim(coalesce(p->>'payer_name', '')), ''),
        'ticket_name', nullif(btrim(coalesce(p->>'description', '')), ''),
        'amount_cents', v_amount
      ));
    end if;

    for v_holder in
      select t.elem from jsonb_array_elements(v_holders) as t(elem)
    loop
      v_target := null;
      v_holder_email := nullif(lower(btrim(coalesce(v_holder->>'email', ''))), '');
      if v_holder_email is not null and position('@' in v_holder_email) > 0 then
        v_target := public.kos_match_member_by_email(v_holder_email);
      end if;
      -- Same email on both tickets of a couple order: the buyer often types
      -- their own email for the partner's ticket. Try the ticket name, then
      -- the linked partner of the member that email belongs to.
      if v_target is not null and v_target = any (v_seen) then
        v_dup_of := v_target;
        v_target := public.kos_match_member_by_name(v_holder->>'name');
        if v_target is null or v_target = any (v_seen) then
          v_target := null;
          select p.id into v_target
            from public.members s
            join public.members p on p.id = s.partner_member_id
           where s.id = v_dup_of
             and p.merged_into is null
             and not (p.id = any (v_seen));
        end if;
      end if;
      if v_target is null then
        v_target := public.kos_match_member_by_name(v_holder->>'name');
      end if;
      if v_target is null then
        v_target := v_member;
      end if;
      if v_target is null or v_target = any (v_seen) then
        continue;
      end if;
      v_seen := array_append(v_seen, v_target);

      if v_pay_id is not null and exists (
        select 1
          from public.kos_dues_events e
         where e.event_type = 'payment_recorded'
           and e.member_id = v_target
           and e.payload->>'provider_payment_id' = v_pay_id
      ) then
        continue;
      end if;

      v_holder_cents := null;
      if coalesce(v_holder->>'amount_cents', '') ~ '^-?[0-9]+$' then
        v_holder_cents := (v_holder->>'amount_cents')::integer;
      end if;
      if v_holder_cents is null then
        v_holder_cents := round(
          v_amount::numeric / greatest(jsonb_array_length(v_holders), 1)
        )::integer;
      end if;
      if v_holder_cents < 0 then
        v_holder_cents := 0;
      end if;
      v_dollars := round(v_holder_cents / 100.0, 2);

      select m.membership_status, m.membership_level
        into v_status, v_level
        from public.members m
       where m.id = v_target
         and m.merged_into is null;
      if not found then
        continue;
      end if;

      v_dues_id := null;
      v_dues_paid := null;
      v_dues_waiver := null;
      v_dues_amount := null;
      select d.id, d.paid, d.waiver_status, d.amount
        into v_dues_id, v_dues_paid, v_dues_waiver, v_dues_amount
        from public.dues_payments d
       where d.member_id = v_target
         and d.membership_year = v_year;

      if found and (coalesce(v_dues_paid, false) or coalesce(v_dues_waiver, '') = 'applied') then
        continue;
      end if;

      v_quote := public.kos_dues_quote(v_year, coalesce(v_level, 'full'));
      v_level := coalesce(nullif(v_quote->>'level', ''), coalesce(v_level, 'full'));
      v_std := coalesce((v_quote->>'amount')::numeric, public.kos_dues_fallback_amount(v_level));
      v_url := nullif(btrim(coalesce(nullif(v_quote->>'zeffy_url', ''), p->>'campaign_url', '')), '');
      v_charge := case when v_dollars > 0 then v_dollars else v_std end;
      v_action := null;

      if v_dues_id is not null then
        update public.dues_payments
           set paid = true,
               paid_date = current_date,
               payment_method = 'card',
               amount = case
                 when coalesce(amount, 0) = 0 and v_dollars > 0 then v_dollars
                 else amount
               end
         where id = v_dues_id
           and paid = false
           and coalesce(waiver_status, '') <> 'applied'
        returning id into v_dues_id;
        if v_dues_id is not null then
          v_action := 'marked_paid';
        end if;
      elsif lower(coalesce(v_status, '')) in ('active', 'lapsed', 'pending-renewal') then
        begin
          insert into public.dues_payments (
            member_id, membership_year, amount, due_date, paid, paid_date, payment_method,
            membership_level, standard_amount, zeffy_campaign_key, notes
          ) values (
            v_target, v_year, v_charge, public.kos_dues_invoice_due_date(), true, current_date, 'card',
            v_level, v_std, v_url, 'Paid via Zeffy. No open dues invoice was on file.'
          )
          returning id into v_dues_id;
          v_action := 'created_paid';
        exception
          when unique_violation then
            update public.dues_payments
               set paid = true,
                   paid_date = current_date,
                   payment_method = 'card'
             where member_id = v_target
               and membership_year = v_year
               and paid = false
               and coalesce(waiver_status, '') <> 'applied'
            returning id into v_dues_id;
            if v_dues_id is not null then
              v_action := 'marked_paid';
            end if;
        end;
      end if;

      if v_action is null or v_dues_id is null then
        continue;
      end if;

      v_activated := false;
      if lower(coalesce(v_status, '')) in ('lapsed', 'pending-renewal') then
        update public.members
           set membership_status = 'active',
               updated_at = now()
         where id = v_target
           and lower(coalesce(membership_status, '')) in ('lapsed', 'pending-renewal');
        insert into public.membership_application_actions (
          member_id, action, note, from_status, to_status, actor_name
        ) values (
          v_target,
          'renewed',
          'Renewed via Zeffy dues payment',
          v_status,
          'active',
          'zeffy-webhook'
        );
        v_activated := true;
      end if;

      insert into public.kos_dues_events (event_type, actor, member_id, membership_year, payload)
      values (
        'payment_recorded',
        'zeffy-webhook',
        v_target,
        v_year,
        jsonb_build_object(
          'provider', coalesce(p->>'provider', 'zeffy'),
          'provider_payment_id', v_pay_id,
          'provider_event_id', p->>'provider_event_id',
          'payment_id', v_id,
          'dues_payment_id', v_dues_id,
          'action', v_action,
          'amount_cents', v_holder_cents,
          'amount', v_dollars,
          'email', v_holder_email,
          'name', nullif(btrim(coalesce(v_holder->>'name', '')), ''),
          'ticket_name', nullif(btrim(coalesce(v_holder->>'ticket_name', '')), ''),
          'membership_level', v_level,
          'activated', v_activated,
          'from_status', v_status
        )
      );

      v_dues_results := v_dues_results || jsonb_build_array(jsonb_build_object(
        'member_id', v_target,
        'dues_payment_id', v_dues_id,
        'action', v_action,
        'amount_cents', v_holder_cents,
        'activated', v_activated
      ));
    end loop;
  end if;

  if not v_duplicate and v_locker_size is null then
    if v_event is not null
       and coalesce(array_length(v_matched, 1), 0) > 0
       and (v_kind = 'event' or v_admission_qty > 0)
    then
      for v_i in 1 .. array_length(v_matched, 1) loop
        v_guests := case
          when v_i = 1 and array_length(v_matched, 1) = 1
            then greatest(v_ticket_count - 1, 0)
          else 0
        end;
        v_share := case when v_i = 1 then v_amount else null end;
        v_rsvp := public.kos_auto_rsvp_from_payment(
          v_event,
          v_matched[v_i],
          v_guests,
          'Tickets purchased via Zeffy',
          v_id,
          v_share
        );
        v_rsvp_results := v_rsvp_results || jsonb_build_array(v_rsvp);
      end loop;
    end if;
  end if;

  if v_locker_size is null and (v_raffle_qty > 0 or v_kind = 'raffle') then
    if v_raffle_qty < 1 then
      v_raffle_qty := greatest(coalesce(nullif(p->>'ticket_count', '')::integer, 1), 1);
    end if;
    v_raffle := public.kos_find_raffle_for_payment(p, v_event);
    if v_raffle is not null and v_raffle_qty > 0 then
      v_raffle_result := public.kos_credit_raffle_from_payment(
        v_id,
        v_raffle,
        v_raffle_qty,
        v_member,
        coalesce(nullif(btrim(coalesce(p->>'payer_name', '')), ''), 'Zeffy guest'),
        p->>'payer_email'
      );
    else
      v_raffle_result := jsonb_build_object(
        'ok', false,
        'reason', case when v_raffle is null then 'raffle_not_linked' else 'no_qty' end,
        'hint', 'Link this raffle to the krewe event in Member Hub, or name the Zeffy raffle line so the webhook can match it.'
      );
    end if;
  end if;

  return jsonb_build_object(
    'ok', true,
    'duplicate', v_duplicate,
    'payment_id', v_id,
    'member_matched', v_member is not null,
    'member_id', v_member,
    'event_id', case when v_locker_size is null then v_event else null end,
    'matched_members', to_jsonb(v_matched),
    'rsvps', v_rsvp_results,
    'raffle_id', v_raffle,
    'raffle_qty', v_raffle_qty,
    'raffle', v_raffle_result,
    'locker', v_locker,
    'vanpool', v_vanpool, -- VANPOOL
    'dues', v_dues_results
  );
end;
$function$;

-- ---------------------------------------------------------------------------
-- 8) Officer tool
-- ---------------------------------------------------------------------------
insert into public.officer_tools (tool_key, label, description, section, sort_order, report_group, sensitive)
values (
  'vanpools',
  'Van pools',
  'Post krewe vans from the Parade tab Van Pools card: paid vans sell seats on their own Zeffy campaign, free vans take Hub reservations. Confirm drivers and see the manifest.',
  'Events',
  76,
  null,
  false
)
on conflict (tool_key) do update set
  label = excluded.label,
  description = excluded.description,
  section = excluded.section,
  sort_order = excluded.sort_order,
  report_group = excluded.report_group,
  sensitive = excluded.sensitive;

insert into public.officer_title_tools (title_key, tool_key)
select tt.title_key, 'vanpools'
from public.officer_title_tools tt
where tt.tool_key = 'parade_security'
on conflict (title_key, tool_key) do nothing;
