-- Krewe of Shamrock: locker map, member holds, and payment matching.
-- NOT APPLIED. Run in the Supabase SQL editor on oazwkwflgbthojvnclfc only
-- right before the matching pull request is merged, and only after Melissa approves.
-- The website does not run this file. Safe to re-run.
-- Run after sql/kos_locker_desk.sql, sql/kos_locker_desk_audit.sql,
-- sql/kos_locker_retire_legacy.sql and sql/kos_locker_detail.sql.
--
-- What this adds:
--   * Layout on public.lockers: bank, grid_row, grid_col, col_span, row_span,
--     filled for all 29 lockers from the locker bank photos.
--   * lockers.pending_until: pending payment lockers are held for their current
--     holder until this time (7 days after this file first runs). Officers see a
--     flag after the deadline. Nothing is released automatically.
--   * public.locker_holds: a 20 minute hold on one locker while the member pays.
--   * public.locker_payment_exceptions: locker payments that no hold claimed.
--   * Member RPCs: member_locker_map (no names), member_hold_locker,
--     member_release_locker_hold.
--   * Officer RPCs: officer_locker_map, officer_locker_release_hold,
--     officer_locker_resolve_exception.
--   * A member can hold up to 2 active lockers (couples) and up to 2 active holds.
--   * An unlinked, paid locker payment of the right size for that member works as
--     a credit: the hold claims it right away and no new payment is needed.
--   * kos_claim_locker_from_payment matches a payment to the payer's active hold
--     (member id first, then email). Renewals saved on a locker they already hold
--     still mark that locker paid. Automatic "next open locker" assignment is off.

alter table public.members add column if not exists partner_email text;
alter table public.payments add column if not exists partner_member_id uuid;

-- ---------------------------------------------------------------------------
-- 1) Layout and pending deadline
-- ---------------------------------------------------------------------------
alter table public.lockers
  add column if not exists bank text,
  add column if not exists grid_row integer,
  add column if not exists grid_col integer,
  add column if not exists col_span integer not null default 1,
  add column if not exists row_span integer not null default 1,
  add column if not exists pending_until timestamptz;

alter table public.lockers drop constraint if exists lockers_bank_check;
alter table public.lockers
  add constraint lockers_bank_check check (bank is null or bank in ('left', 'right'));

comment on column public.lockers.pending_until is
  'Pending payment lockers: the current holder can put this locker on hold and pay until this time. After it, the officer map flags the locker for release. Never released automatically.';

-- Photo layout.
-- Left bank: LL1 LL2 LL3 over LL4 LL5 LL6.
-- Right bank: RL1 RL2 RL3 over RL4 RL5 RL6, then small columns
-- RS1,4,7,10,13 and RS2,5,8,11,14, then RL7 over RL8, then RS3,6,9,12,15.
-- Large lockers span the height of two to three small rows.
update public.lockers l
   set bank = v.bank,
       grid_row = v.grid_row,
       grid_col = v.grid_col,
       col_span = 1,
       row_span = v.row_span
  from (values
    ('LL1', 'left', 1, 1, 1),
    ('LL2', 'left', 1, 2, 1),
    ('LL3', 'left', 1, 3, 1),
    ('LL4', 'left', 2, 1, 1),
    ('LL5', 'left', 2, 2, 1),
    ('LL6', 'left', 2, 3, 1),
    ('RL1', 'right', 1, 1, 3),
    ('RL2', 'right', 1, 2, 3),
    ('RL3', 'right', 1, 3, 3),
    ('RL4', 'right', 4, 1, 3),
    ('RL5', 'right', 4, 2, 3),
    ('RL6', 'right', 4, 3, 3),
    ('RS1', 'right', 1, 4, 1),
    ('RS4', 'right', 2, 4, 1),
    ('RS7', 'right', 3, 4, 2),
    ('RS10', 'right', 5, 4, 1),
    ('RS13', 'right', 6, 4, 1),
    ('RS2', 'right', 1, 5, 1),
    ('RS5', 'right', 2, 5, 1),
    ('RS8', 'right', 3, 5, 2),
    ('RS11', 'right', 5, 5, 1),
    ('RS14', 'right', 6, 5, 1),
    ('RL7', 'right', 1, 6, 3),
    ('RL8', 'right', 4, 6, 3),
    ('RS3', 'right', 1, 7, 1),
    ('RS6', 'right', 2, 7, 1),
    ('RS9', 'right', 3, 7, 2),
    ('RS12', 'right', 5, 7, 1),
    ('RS15', 'right', 6, 7, 1)
  ) as v(locker_number, bank, grid_row, grid_col, row_span)
 where upper(l.locker_number) = v.locker_number;

-- Existing pending payment lockers get 7 days from this run. Re-runs keep the date.
update public.lockers
   set pending_until = now() + interval '7 days'
 where status = 'pending_payment'
   and pending_until is null;

-- Keep pending_until in step with status from here on.
create or replace function public.lockers_pending_deadline()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $fn$
begin
  if new.status = 'pending_payment' then
    if new.pending_until is null then
      new.pending_until := now() + interval '7 days';
    end if;
  else
    new.pending_until := null;
  end if;
  return new;
end;
$fn$;

drop trigger if exists lockers_pending_deadline on public.lockers;
create trigger lockers_pending_deadline
  before insert or update on public.lockers
  for each row execute function public.lockers_pending_deadline();

-- ---------------------------------------------------------------------------
-- 2) Up to 2 active lockers per member (couples)
-- ---------------------------------------------------------------------------
drop index if exists public.lockers_one_active_member;
create index if not exists lockers_active_member_idx
  on public.lockers (member_id)
  where member_id is not null and status in ('assigned', 'pending_payment', 'comp');

create or replace function public.lockers_limit_member_lockers()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $fn$
declare
  v_count int;
begin
  if new.member_id is null or new.status not in ('assigned', 'pending_payment', 'comp') then
    return new;
  end if;
  perform pg_advisory_xact_lock(hashtext('locker-member'), hashtext(new.member_id::text));
  select count(*) into v_count
  from public.lockers l
  where l.member_id = new.member_id
    and l.id <> new.id
    and l.status in ('assigned', 'pending_payment', 'comp');
  if v_count >= 2 then
    raise exception 'A member can hold up to 2 lockers.' using errcode = '23505';
  end if;
  return new;
end;
$fn$;

drop trigger if exists lockers_limit_member_lockers on public.lockers;
create trigger lockers_limit_member_lockers
  before insert or update of member_id, status on public.lockers
  for each row execute function public.lockers_limit_member_lockers();

-- Officer assign: allow a second locker, refuse a third.
create or replace function public.officer_locker_assign(p_member_id uuid default null, p_reservation_id uuid default null, p_locker_number text default null, p_confirm_size boolean default false)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $fn$
declare
  v_res public.locker_reservations%rowtype;
  v_lock public.lockers%rowtype;
  v_member uuid;
  v_name text;
  v_size text;
  v_payment uuid;
  v_res_id uuid;
  v_held text;
  v_held_count int;
  v_num text := upper(btrim(coalesce(p_locker_number, '')));
  v_open int;
begin
  if not public.kos_can_manage_lockers() then
    return jsonb_build_object('ok', false, 'message', 'Officers only.');
  end if;
  perform set_config('kos.locker_officer', '1', true);

  if p_reservation_id is not null then
    select * into v_res
    from public.locker_reservations
    where id = p_reservation_id and status <> 'cancelled'
    for update;
    if not found then
      return jsonb_build_object('ok', false, 'message', 'That waiting list row was not found.');
    end if;
    if v_res.locker_id is not null and not coalesce(v_res.is_renewal, false) then
      return jsonb_build_object('ok', false, 'message', 'That person already has a locker. Change their locker instead.');
    end if;
    v_member := coalesce(p_member_id, v_res.member_id);
    v_name := public.kos_locker_person_name(v_member, v_res.requester_name);
    v_size := v_res.size;
    v_payment := v_res.payment_id;
    v_res_id := v_res.id;
  elsif p_member_id is not null then
    v_member := p_member_id;
    if not exists (
      select 1 from public.members m
      where m.id = v_member and m.merged_into is null
    ) then
      return jsonb_build_object('ok', false, 'message', 'That member is not on the roster.');
    end if;
    v_name := public.kos_locker_person_name(v_member, null);
    select count(*) into v_open
    from public.locker_reservations r
    where r.member_id = v_member
      and r.locker_id is null
      and r.status in ('queued', 'assigned')
      and coalesce(r.is_renewal, false) = false;
    if v_open > 1 then
      return jsonb_build_object('ok', false, 'message', 'That member has more than one waiting row. Pick the waiting list entry.');
    end if;
    select * into v_res
    from public.locker_reservations r
    where r.member_id = v_member
      and r.locker_id is null
      and r.status in ('queued', 'assigned')
      and coalesce(r.is_renewal, false) = false
    order by r.created_at, r.id
    limit 1;
    if found then
      v_size := v_res.size;
      v_payment := v_res.payment_id;
      v_res_id := v_res.id;
    end if;
  else
    return jsonb_build_object('ok', false, 'message', 'Choose a roster member or someone on the waiting list.');
  end if;

  if v_name is null then
    return jsonb_build_object('ok', false, 'message', 'That person needs a name on the roster before a locker can be assigned.');
  end if;
  if v_num = '' then
    return jsonb_build_object('ok', false, 'message', 'Choose an open locker.');
  end if;

  if v_member is not null then
    select count(*), string_agg(locker_number, ' and ' order by locker_number)
      into v_held_count, v_held
    from public.lockers
    where member_id = v_member
      and status in ('assigned', 'pending_payment', 'comp', 'paid');
    if v_held_count >= 2 then
      return jsonb_build_object('ok', false, 'message', 'This member already has 2 lockers, ' || v_held || '. Move or free one first.');
    end if;
  end if;

  select * into v_lock from public.lockers where locker_number = v_num for update;
  if not found then
    return jsonb_build_object('ok', false, 'message', 'No locker with that number.');
  end if;
  if v_lock.status = 'comp' then
    return jsonb_build_object('ok', false, 'message', 'That locker is comp. Free it before assigning someone else.');
  end if;
  if v_lock.status <> 'available'
     or v_lock.member_id is not null
     or nullif(btrim(coalesce(v_lock.holder_name, '')), '') is not null then
    return jsonb_build_object('ok', false, 'message', 'That locker is not open.');
  end if;
  if v_size is not null and v_size <> v_lock.size and not coalesce(p_confirm_size, false) then
    return jsonb_build_object(
      'ok', false,
      'code', 'size_mismatch',
      'message', 'This person asked for a ' || v_size || ' locker. ' || v_num || ' is ' || v_lock.size || '. Confirm to assign it anyway.'
    );
  end if;
  if exists (
    select 1 from public.locker_holds h
    where h.locker_id = v_lock.id and h.status = 'active' and h.expires_at > now()
      and (v_member is null or h.member_id is distinct from v_member)
  ) then
    return jsonb_build_object('ok', false, 'message', 'A member has ' || v_num || ' on hold while they pay. Try again after the hold ends, or release the hold.');
  end if;

  update public.lockers
     set member_id = v_member,
         holder_name = v_name,
         holder_email = null,
         payment_id = case when v_size is null or v_size = v_lock.size then v_payment else null end,
         payment_unverified = false,
         assigned_at = now(),
         status = case
           when (v_size is null or v_size = v_lock.size) and v_payment is not null then 'assigned'
           else 'pending_payment'
         end
   where id = v_lock.id;

  if v_res_id is not null then
    update public.locker_reservations
       set locker_id = v_lock.id,
           status = 'assigned',
           member_id = coalesce(member_id, v_member),
           requester_name = v_name
     where id = v_res_id;
  end if;

  update public.locker_reservations
     set status = 'cancelled',
         notes = left(btrim(coalesce(notes, '') || ' Closed because a locker was assigned.'), 500)
   where id is distinct from v_res_id
     and status in ('queued', 'assigned')
     and coalesce(is_renewal, false) = false
     and locker_id is null
     and member_id = v_member
     and (v_size is null or size = v_lock.size);

  perform public.kos_locker_history(
    v_lock.id, v_member, v_name, 'assign', null, v_num,
    case when v_size is null or v_size = v_lock.size then v_payment else null end,
    case when v_size is not null and v_size <> v_lock.size then 'Assigned across sizes.' else null end
  );

  return jsonb_build_object('ok', true, 'locker_number', v_num, 'holder_name', v_name, 'message', 'Assigned ' || v_num || ' to ' || v_name || '.');
end;
$fn$;

-- Officer detail edit: linking a member is blocked only when they already hold 2 others.
do $patch$
declare
  v_def text;
begin
  if to_regprocedure('public.officer_locker_update_details(text,uuid,text,text,text)') is null then
    return;
  end if;
  v_def := pg_get_functiondef('public.officer_locker_update_details(text,uuid,text,text,text)'::regprocedure);
  if position('v_other_count' in v_def) = 0 then
    v_def := replace(v_def, 'v_other text;', 'v_other text;' || chr(10) || '  v_other_count int;');
    v_def := replace(v_def,
      'select l.locker_number into v_other',
      'select count(*), string_agg(l.locker_number, '' and '' order by l.locker_number) into v_other_count, v_other');
    v_def := replace(v_def, 'if v_other is not null then', 'if coalesce(v_other_count, 0) >= 2 then');
    v_def := replace(v_def,
      '''That member already has locker '' || v_other || ''. Open '' || v_other || '' and move or free it first.''',
      '''That member already has 2 lockers, '' || v_other || ''. Move or free one first.''');
    if position('v_other_count' in v_def) = 0 or position('>= 2 then' in v_def) = 0 then
      raise exception 'Could not relax the 2 locker check in officer_locker_update_details.';
    end if;
    execute v_def;
  end if;
end;
$patch$;

-- ---------------------------------------------------------------------------
-- 3) Holds and exceptions
-- ---------------------------------------------------------------------------
create table if not exists public.locker_holds (
  id uuid primary key default gen_random_uuid(),
  locker_id uuid not null references public.lockers(id) on delete cascade,
  member_id uuid references public.members(id) on delete set null,
  holder_email text,
  size text not null check (size in ('small', 'large')),
  kind text not null default 'new' check (kind in ('new', 'renewal', 'switch', 'pending')),
  renew_from_locker_id uuid references public.lockers(id) on delete set null,
  status text not null default 'active' check (status in ('active', 'paid', 'expired', 'released', 'late')),
  expires_at timestamptz not null,
  payment_id uuid references public.payments(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

comment on table public.locker_holds is
  'A member holds one locker for 20 minutes while they pay on Zeffy. The payment is matched to the hold.';

create unique index if not exists locker_holds_one_active_locker
  on public.locker_holds (locker_id) where status = 'active';
create index if not exists locker_holds_member_idx on public.locker_holds (member_id, status);
create index if not exists locker_holds_payment_idx on public.locker_holds (payment_id) where payment_id is not null;

alter table public.locker_holds enable row level security;
revoke all on public.locker_holds from anon, authenticated;

create table if not exists public.locker_payment_exceptions (
  id uuid primary key default gen_random_uuid(),
  payment_id uuid not null unique references public.payments(id) on delete cascade,
  member_id uuid references public.members(id) on delete set null,
  size text,
  reason text not null,
  status text not null default 'open' check (status in ('open', 'resolved')),
  note text,
  created_at timestamptz not null default now(),
  resolved_at timestamptz
);

comment on table public.locker_payment_exceptions is
  'Locker payments that no hold claimed. Officers match them on the Locker Desk.';

alter table public.locker_payment_exceptions enable row level security;
revoke all on public.locker_payment_exceptions from anon, authenticated;

-- ---------------------------------------------------------------------------
-- 4) Helpers
-- ---------------------------------------------------------------------------

-- Mark holds whose 20 minutes ran out.
create or replace function public.kos_locker_expire_holds()
returns void
language sql
security definer
set search_path to 'public'
as $fn$
  update public.locker_holds
     set status = 'expired', updated_at = now()
   where status = 'active' and expires_at <= now();
$fn$;

-- Is this locker held by the signed-in member? member id first, then holder email.
create or replace function public.kos_locker_is_mine(p_lock public.lockers, p_member uuid, p_email text)
returns boolean
language sql
immutable
as $fn$
  select coalesce(
    (p_member is not null and p_lock.member_id = p_member)
      or (coalesce(p_email, '') <> '' and lower(btrim(coalesce(p_lock.holder_email, ''))) = p_email),
    false);
$fn$;

-- Locker units a payment covers.
create or replace function public.kos_locker_payment_units(p_amount integer, p_size text)
returns integer
language sql
immutable
as $fn$
  select case
    when p_size = 'small' and coalesce(p_amount, 0) >= 7500 then greatest(1, (p_amount + 2000) / 7500)
    when p_size = 'large' and coalesce(p_amount, 0) >= 20000 then greatest(1, (p_amount + 2000) / 20000)
    else 1
  end;
$fn$;

-- Paid locker payments for this member (member id, payer email, or roster email)
-- that are not linked to any locker or paid hold. A paid waiting list row that
-- has no locker yet still counts as credit, so the member can pick a locker
-- without paying again. Each row is one unit of credit for its size.
create or replace function public.kos_locker_credits(p_member uuid, p_emails text[])
returns table (payment_id uuid, size text, paid_at timestamptz, amount_cents integer, unit integer)
language sql
stable
security definer
set search_path to 'public'
as $fn$
  with cand as (
    select p.id, p.created_at, p.amount_cents,
           public.kos_locker_payment_size_safe(p.description, p.amount_cents, p.raw) as size
    from public.payments p
    where lower(coalesce(p.status, '')) in ('succeeded', 'paid', 'complete', 'completed')
      and (
        (p_member is not null and (p.member_id = p_member or p.partner_member_id = p_member))
        or (coalesce(array_length(p_emails, 1), 0) > 0 and lower(btrim(coalesce(p.payer_email, ''))) = any (p_emails))
      )
  ),
  sized as (
    select c.*, public.kos_locker_payment_units(c.amount_cents, c.size) as units
    from cand c
    where c.size in ('small', 'large')
  ),
  used as (
    select s.id,
      (select count(*) from public.lockers l where l.payment_id = s.id)
      + (select count(*) from public.locker_reservations r
          where r.payment_id = s.id and r.status <> 'cancelled'
            and r.locker_id is not null
            and not exists (select 1 from public.lockers l2 where l2.id = r.locker_id and l2.payment_id = s.id))
      + (select count(*) from public.locker_holds h
          where h.payment_id = s.id and h.status = 'paid'
            and not exists (select 1 from public.lockers l3 where l3.id = h.locker_id and l3.payment_id = s.id)
            and not exists (
              select 1 from public.locker_reservations r3
              where r3.locker_id = h.locker_id and r3.payment_id = s.id and r3.status <> 'cancelled'
                and not exists (select 1 from public.lockers l4 where l4.id = r3.locker_id and l4.payment_id = s.id)))
      as used_units
    from sized s
  )
  select s.id, s.size, s.created_at, s.amount_cents, g.unit::int
  from sized s
  join used u on u.id = s.id
  cross join lateral generate_series(1, s.units) as g(unit)
  where g.unit > u.used_units
    and not exists (
      select 1 from public.locker_payment_exceptions e
      where e.payment_id = s.id and e.status = 'resolved'
    )
  order by s.created_at, s.id, g.unit;
$fn$;

-- Put a paid hold's member on its locker.
create or replace function public.kos_locker_apply_hold(p_hold_id uuid, p_payment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $fn$
declare
  v_hold public.locker_holds%rowtype;
  v_lock public.lockers%rowtype;
  v_from public.lockers%rowtype;
  v_name text;
  v_email text;
  v_action text := 'assign';
begin
  perform set_config('kos.locker_officer', '1', true);

  select * into v_hold from public.locker_holds where id = p_hold_id for update;
  if not found then
    return jsonb_build_object('ok', false, 'reason', 'hold_not_found');
  end if;
  select * into v_lock from public.lockers where id = v_hold.locker_id for update;
  if not found then
    return jsonb_build_object('ok', false, 'reason', 'locker_not_found');
  end if;

  v_email := nullif(lower(btrim(coalesce(v_hold.holder_email, ''))), '');
  if v_email is null then
    select nullif(lower(btrim(coalesce(m.email, ''))), '') into v_email
    from public.members m
    where m.id = v_hold.member_id;
  end if;

  if v_hold.kind in ('renewal', 'pending') then
    -- Same holder keeps the locker. Just link the payment.
    update public.lockers
       set payment_id = p_payment_id,
           payment_unverified = false,
           status = 'assigned',
           member_id = coalesce(member_id, v_hold.member_id),
           holder_email = coalesce(holder_email, v_email)
     where id = v_lock.id;
    v_action := 'link_payment';
  else
    if v_lock.status <> 'available' then
      return jsonb_build_object('ok', false, 'reason', 'locker_taken', 'locker_number', v_lock.locker_number);
    end if;
    v_name := coalesce(
      public.kos_locker_person_name(v_hold.member_id, null),
      (select nullif(btrim(coalesce(p.payer_name, '')), '') from public.payments p where p.id = p_payment_id),
      v_email,
      'Member'
    );
    if v_hold.kind = 'switch' and v_hold.renew_from_locker_id is not null then
      select * into v_from from public.lockers where id = v_hold.renew_from_locker_id for update;
    end if;
    -- Free the old locker first so a member with 2 lockers stays within the limit.
    if v_from.id is not null and v_from.id <> v_lock.id
       and v_from.status in ('assigned', 'pending_payment')
       and public.kos_locker_is_mine(v_from, v_hold.member_id, v_email) then
      perform set_config('kos.locker_officer', '1', true);
      update public.lockers set status = 'available' where id = v_from.id;
      update public.locker_reservations
         set status = 'cancelled',
             notes = left(btrim(coalesce(notes, '') || ' Switched to ' || v_lock.locker_number || ' on renewal.'), 500)
       where locker_id = v_from.id and status <> 'cancelled';
      perform public.kos_locker_history(v_from.id, v_hold.member_id, v_name, 'move', v_from.locker_number, v_lock.locker_number, p_payment_id, 'Member switched lockers on renewal.');
      v_action := 'move';
    end if;
    update public.lockers
       set status = 'assigned',
           member_id = v_hold.member_id,
           holder_name = v_name,
           holder_email = v_email,
           payment_id = p_payment_id,
           payment_unverified = false,
           assigned_at = now()
     where id = v_lock.id;
  end if;

  -- Record the paid locker on a reservation so renewals and reports see it.
  update public.locker_reservations
     set status = 'cancelled'
   where locker_id = v_lock.id
     and status <> 'cancelled'
     and payment_id is null
     and v_hold.kind in ('renewal', 'pending');

  insert into public.locker_reservations (
    member_id, requester_name, requester_email, size, notes, status, locker_id, is_renewal, payment_id, source
  )
  select
    v_hold.member_id,
    coalesce(public.kos_locker_person_name(v_hold.member_id, null), v_email, 'Member'),
    v_email,
    v_lock.size,
    case v_hold.kind
      when 'renewal' then 'Renewal paid from the locker map'
      when 'switch' then 'Renewal, switched lockers on the locker map'
      when 'pending' then 'Pending locker paid from the locker map'
      else 'Picked on the locker map'
    end,
    'assigned',
    v_lock.id,
    v_hold.kind in ('renewal', 'switch'),
    p_payment_id,
    'zeffy'
  where not exists (
    select 1 from public.locker_reservations r
    where r.locker_id = v_lock.id and r.payment_id = p_payment_id and r.status <> 'cancelled'
  );

  -- A paid waiting list row with no locker that paid for this hold is now placed.
  update public.locker_reservations
     set status = 'cancelled',
         notes = left(btrim(coalesce(notes, '') || ' Placed on ' || v_lock.locker_number || ' from the locker map.'), 500)
   where payment_id = p_payment_id
     and locker_id is null
     and status <> 'cancelled';

  update public.locker_holds
     set status = 'paid', payment_id = p_payment_id, updated_at = now()
   where id = v_hold.id;

  if v_action <> 'move' then
    perform public.kos_locker_history(
      v_lock.id, v_hold.member_id, public.kos_locker_person_name(v_hold.member_id, v_lock.holder_name),
      v_action, null, v_lock.locker_number, p_payment_id,
      case when v_hold.kind = 'renewal' then 'Renewal paid from the locker map.'
           when v_hold.kind = 'pending' then 'Pending locker paid from the locker map.'
           else 'Picked on the locker map.' end
    );
  end if;

  -- Keep the exception open while the payment still has unused units.
  update public.locker_payment_exceptions e
     set status = 'resolved', resolved_at = now(),
         note = coalesce(e.note || ' ', '') || 'Claimed by a hold on ' || v_lock.locker_number || '.'
   where e.payment_id = p_payment_id and e.status = 'open'
     and not exists (
       select 1
       from public.payments p
       cross join lateral (
         select public.kos_locker_payment_size_safe(p.description, p.amount_cents, p.raw) as size
       ) z
       where p.id = p_payment_id
         and (select count(*) from public.lockers l where l.payment_id = p.id)
           + (select count(*) from public.locker_reservations r
               where r.payment_id = p.id and r.status <> 'cancelled'
                 and r.locker_id is not null
                 and not exists (select 1 from public.lockers l2 where l2.id = r.locker_id and l2.payment_id = p.id))
           < public.kos_locker_payment_units(p.amount_cents, z.size)
     );

  return jsonb_build_object(
    'ok', true,
    'hold_id', v_hold.id,
    'locker_id', v_lock.id,
    'locker_number', v_lock.locker_number,
    'size', v_lock.size,
    'kind', v_hold.kind,
    'from_locker_number', v_from.locker_number
  );
end;
$fn$;

-- Emails that belong to the signed-in member.
create or replace function public.kos_locker_my_emails(p_member uuid)
returns text[]
language sql
stable
security definer
set search_path to 'public'
as $fn$
  select coalesce(array_agg(distinct e), '{}')
  from (
    select lower(btrim(auth.jwt() ->> 'email')) as e
    union
    select lower(btrim(m.email)) from public.members m where m.id = p_member
    union
    select lower(btrim(m.partner_email)) from public.members m where m.id = p_member
  ) x
  where e is not null and position('@' in e) > 0;
$fn$;



-- ---------------------------------------------------------------------------
-- 5) Member map
-- ---------------------------------------------------------------------------
create or replace function public.member_locker_map()
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $fn$
declare
  v_member uuid := public.kos_current_member_id();
  v_email text := lower(btrim(coalesce(auth.jwt() ->> 'email', '')));
  v_emails text[];
  v_lockers jsonb;
  v_holds jsonb;
  v_credits jsonb;
  v_mine int;
begin
  if auth.uid() is null then
    return jsonb_build_object('ok', false, 'message', 'Sign in to see the locker map.');
  end if;
  perform public.kos_locker_expire_holds();
  v_emails := public.kos_locker_my_emails(v_member);

  select coalesce(jsonb_agg(to_jsonb(x) order by x.bank, x.grid_col, x.grid_row), '[]'::jsonb)
    into v_lockers
  from (
    select
      l.id,
      l.locker_number,
      l.size,
      l.bank,
      l.grid_row,
      l.grid_col,
      l.col_span,
      l.row_span,
      case
        when h.id is not null and (
          (v_member is not null and h.member_id = v_member)
          or (v_email <> '' and lower(coalesce(h.holder_email, '')) = v_email)
        ) then 'my_hold'
        when h.id is not null then 'held'
        when l.status = 'comp' then 'comp'
        when public.kos_locker_is_mine(l, v_member, v_email) and l.status = 'pending_payment' then
          case when l.pending_until is null or l.pending_until > now() then 'pending_mine' else 'taken' end
        when public.kos_locker_is_mine(l, v_member, v_email) then 'mine'
        when l.status = 'available' then 'open'
        else 'taken'
      end as state,
      case
        when public.kos_locker_is_mine(l, v_member, v_email) and l.status = 'pending_payment' then l.pending_until
      end as pending_until,
      (
        public.kos_locker_is_mine(l, v_member, v_email)
        and l.status in ('assigned', 'pending_payment')
      ) as mine
    from public.lockers l
    left join public.locker_holds h
      on h.locker_id = l.id and h.status = 'active' and h.expires_at > now()
    where coalesce(l.is_demo, false) = false
  ) x;

  select coalesce(jsonb_agg(jsonb_build_object(
      'id', h.id,
      'locker_id', h.locker_id,
      'locker_number', l.locker_number,
      'size', h.size,
      'kind', h.kind,
      'expires_at', h.expires_at,
      'from_locker_number', f.locker_number
    ) order by h.created_at), '[]'::jsonb)
    into v_holds
  from public.locker_holds h
  join public.lockers l on l.id = h.locker_id
  left join public.lockers f on f.id = h.renew_from_locker_id
  where h.status = 'active' and h.expires_at > now()
    and (
      (v_member is not null and h.member_id = v_member)
      or (v_email <> '' and lower(coalesce(h.holder_email, '')) = v_email)
    );

  select jsonb_build_object(
      'small', count(*) filter (where c.size = 'small'),
      'large', count(*) filter (where c.size = 'large')
    )
    into v_credits
  from public.kos_locker_credits(v_member, v_emails) c;

  select count(*) into v_mine
  from public.lockers l
  where public.kos_locker_is_mine(l, v_member, v_email)
    and l.status in ('assigned', 'pending_payment', 'comp');

  return jsonb_build_object(
    'ok', true,
    'hold_minutes', 20,
    'max_lockers', 2,
    'my_locker_count', v_mine,
    'lockers', v_lockers,
    'holds', v_holds,
    'credits', v_credits,
    'server_now', now()
  );
end;
$fn$;

-- ---------------------------------------------------------------------------
-- 6) Hold a locker
--    p_renew_from: when renewing, the locker the member wants to give up in
--    exchange for this one. Null means keep or add.
-- ---------------------------------------------------------------------------
create or replace function public.member_hold_locker(p_locker_id uuid, p_renew_from uuid default null)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $fn$
declare
  v_member uuid := public.kos_current_member_id();
  v_email text := lower(btrim(coalesce(auth.jwt() ->> 'email', '')));
  v_emails text[];
  v_lock public.lockers%rowtype;
  v_from public.lockers%rowtype;
  v_kind text;
  v_mine_count int;
  v_hold_count int;
  v_hold public.locker_holds%rowtype;
  v_other uuid;
  v_credit uuid;
  v_applied jsonb;
  v_expires timestamptz;
begin
  if auth.uid() is null then
    return jsonb_build_object('ok', false, 'message', 'Sign in to pick a locker.');
  end if;
  if p_locker_id is null then
    return jsonb_build_object('ok', false, 'message', 'Choose a locker.');
  end if;
  perform pg_advisory_xact_lock(hashtext('locker-hold'), hashtext(coalesce(v_member::text, v_email, '')));
  perform public.kos_locker_expire_holds();

  select * into v_lock from public.lockers where id = p_locker_id for update;
  if not found or coalesce(v_lock.is_demo, false) then
    return jsonb_build_object('ok', false, 'message', 'That locker was not found.');
  end if;
  if v_lock.size not in ('small', 'large') then
    return jsonb_build_object('ok', false, 'message', 'This locker cannot be picked online.');
  end if;
  if v_lock.status = 'comp' then
    return jsonb_build_object('ok', false, 'message', v_lock.locker_number || ' is not available.');
  end if;

  -- Already held by this member: return the same hold.
  select * into v_hold
  from public.locker_holds
  where locker_id = v_lock.id and status = 'active' and expires_at > now()
  for update;
  if found then
    if (v_member is not null and v_hold.member_id = v_member)
       or (v_email <> '' and lower(coalesce(v_hold.holder_email, '')) = v_email) then
      return jsonb_build_object('ok', true, 'hold_id', v_hold.id, 'locker_number', v_lock.locker_number,
        'size', v_hold.size, 'kind', v_hold.kind, 'expires_at', v_hold.expires_at, 'paid', false,
        'message', v_lock.locker_number || ' is already on hold for you.');
    end if;
    return jsonb_build_object('ok', false, 'message', 'Someone else has ' || v_lock.locker_number || ' on hold right now. Pick another locker.');
  end if;
  -- An expired active row blocks the unique index until cleaned. Clean again under the lock.
  update public.locker_holds set status = 'expired', updated_at = now()
   where locker_id = v_lock.id and status = 'active' and expires_at <= now();

  if public.kos_locker_is_mine(v_lock, v_member, v_email) then
    if v_lock.status = 'assigned' then
      v_kind := 'renewal';
    elsif v_lock.status = 'pending_payment' then
      if v_lock.pending_until is not null and v_lock.pending_until <= now() then
        return jsonb_build_object('ok', false, 'message', 'The time to pay for ' || v_lock.locker_number || ' has passed. Please see an officer.');
      end if;
      v_kind := 'pending';
    else
      return jsonb_build_object('ok', false, 'message', v_lock.locker_number || ' cannot be picked.');
    end if;
  elsif v_lock.status = 'available' then
    if p_renew_from is not null then
      select * into v_from from public.lockers where id = p_renew_from for update;
      if not found or not public.kos_locker_is_mine(v_from, v_member, v_email)
         or v_from.status not in ('assigned', 'pending_payment') then
        return jsonb_build_object('ok', false, 'message', 'You can only switch from a locker you hold.');
      end if;
      if v_from.size <> v_lock.size then
        return jsonb_build_object('ok', false, 'message', 'Switch to a locker of the same size. ' || v_from.locker_number || ' is ' || v_from.size || ' and ' || v_lock.locker_number || ' is ' || v_lock.size || '.');
      end if;
      v_kind := 'switch';
    else
      v_kind := 'new';
    end if;
  else
    return jsonb_build_object('ok', false, 'message', v_lock.locker_number || ' is taken. Pick an open locker.');
  end if;

  -- A renewal of one locker is either keep or switch, never both. Starting one
  -- releases the member's other active hold for the same locker.
  if v_kind = 'switch' then
    update public.locker_holds h
       set status = 'released', updated_at = now()
     where h.locker_id = v_from.id and h.kind = 'renewal'
       and h.status = 'active' and h.expires_at > now()
       and ((v_member is not null and h.member_id = v_member)
         or (v_email <> '' and lower(coalesce(h.holder_email, '')) = v_email));
  elsif v_kind = 'renewal' then
    update public.locker_holds h
       set status = 'released', updated_at = now()
     where h.renew_from_locker_id = v_lock.id and h.kind = 'switch'
       and h.status = 'active' and h.expires_at > now()
       and ((v_member is not null and h.member_id = v_member)
         or (v_email <> '' and lower(coalesce(h.holder_email, '')) = v_email));
  end if;

  -- Limits: up to 2 active holds, and up to 2 lockers counting new holds.
  select count(*) into v_hold_count
  from public.locker_holds h
  where h.status = 'active' and h.expires_at > now()
    and (
      (v_member is not null and h.member_id = v_member)
      or (v_email <> '' and lower(coalesce(h.holder_email, '')) = v_email)
    );
  if v_hold_count >= 2 then
    return jsonb_build_object('ok', false, 'message', 'You already have 2 lockers on hold. Pay for one or release it first.');
  end if;

  if v_kind = 'new' then
    select count(*) into v_mine_count
    from public.lockers l
    where public.kos_locker_is_mine(l, v_member, v_email)
      and l.status in ('assigned', 'pending_payment', 'comp');
    select v_mine_count + count(*) into v_mine_count
    from public.locker_holds h
    where h.status = 'active' and h.expires_at > now()
      and h.kind = 'new'
      and (
        (v_member is not null and h.member_id = v_member)
        or (v_email <> '' and lower(coalesce(h.holder_email, '')) = v_email)
      );
    if v_mine_count >= 2 then
      return jsonb_build_object('ok', false, 'message', 'A member can hold up to 2 lockers. To change a locker, use Switch on the locker you want to give up.');
    end if;
  end if;

  if v_kind = 'switch' and exists (
    select 1 from public.locker_holds h
    where h.status = 'active' and h.expires_at > now()
      and h.renew_from_locker_id = v_from.id
  ) then
    return jsonb_build_object('ok', false, 'message', 'You already have a switch on hold from ' || v_from.locker_number || '.');
  end if;

  v_expires := now() + interval '20 minutes';
  if v_kind = 'pending' and v_lock.pending_until is not null then
    v_expires := least(v_expires, v_lock.pending_until);
  end if;

  insert into public.locker_holds (
    locker_id, member_id, holder_email, size, kind, renew_from_locker_id, status, expires_at
  ) values (
    v_lock.id, v_member, nullif(v_email, ''), v_lock.size, v_kind,
    case when v_kind = 'switch' then v_from.id end,
    'active', v_expires
  )
  returning * into v_hold;

  -- Credit: an unlinked paid locker payment of this size claims the hold now.
  -- A switch needs a new payment only when the size changes, which is not allowed,
  -- so a switch never uses a credit. A renewal keep uses the renewal payment.
  if v_kind in ('new', 'pending') then
    v_emails := public.kos_locker_my_emails(v_member);
    select c.payment_id into v_credit
    from public.kos_locker_credits(v_member, v_emails) c
    where c.size = v_lock.size
    order by c.paid_at, c.payment_id
    limit 1;
    if v_credit is not null then
      v_applied := public.kos_locker_apply_hold(v_hold.id, v_credit);
      if coalesce((v_applied->>'ok')::boolean, false) then
        return jsonb_build_object(
          'ok', true, 'paid', true, 'credit', true,
          'hold_id', v_hold.id,
          'locker_number', v_lock.locker_number,
          'size', v_lock.size,
          'kind', v_kind,
          'message', 'Your earlier payment covers ' || v_lock.locker_number || '. It is yours, and you do not need to pay again.'
        );
      end if;
    end if;
  end if;

  return jsonb_build_object(
    'ok', true, 'paid', false,
    'hold_id', v_hold.id,
    'locker_id', v_lock.id,
    'locker_number', v_lock.locker_number,
    'size', v_lock.size,
    'kind', v_kind,
    'expires_at', v_hold.expires_at,
    'from_locker_number', case when v_kind = 'switch' then v_from.locker_number end,
    'message', v_lock.locker_number || ' is on hold for 20 minutes. Pay on Zeffy before the timer ends.'
  );
end;
$fn$;

create or replace function public.member_release_locker_hold(p_hold_id uuid)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $fn$
declare
  v_member uuid := public.kos_current_member_id();
  v_email text := lower(btrim(coalesce(auth.jwt() ->> 'email', '')));
  v_number text;
begin
  if auth.uid() is null then
    return jsonb_build_object('ok', false, 'message', 'Sign in first.');
  end if;
  update public.locker_holds h
     set status = 'released', updated_at = now()
    from public.lockers l
   where h.id = p_hold_id
     and l.id = h.locker_id
     and h.status = 'active'
     and (
       (v_member is not null and h.member_id = v_member)
       or (v_email <> '' and lower(coalesce(h.holder_email, '')) = v_email)
     )
  returning l.locker_number into v_number;
  if v_number is null then
    return jsonb_build_object('ok', false, 'message', 'That hold is no longer active.');
  end if;
  return jsonb_build_object('ok', true, 'locker_number', v_number, 'message', 'Released ' || v_number || '.');
end;
$fn$;


-- ---------------------------------------------------------------------------
-- 7) Payment matching. Called by the Zeffy webhook after kos_record_payment.
-- ---------------------------------------------------------------------------
create or replace function public.kos_claim_locker_from_payment(p_payment_id uuid, p jsonb)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $fn$
declare
  v_size text;
  v_emails text[] := '{}';
  v_email text;
  v_pay_email text;
  v_pay_name text;
  v_pay_member uuid;
  v_amount int;
  v_qty int;
  v_applied int;
  v_hold public.locker_holds%rowtype;
  v_res public.locker_reservations%rowtype;
  v_number text;
  v_holder text;
  v_holder_email text;
  v_claimed jsonb := '[]'::jsonb;
  v_one jsonb;
  v_reason text;
  v_result jsonb;
  v_units_used int;
  v_members uuid[] := '{}';
begin
  if p_payment_id is null then
    return jsonb_build_object('ok', false, 'locker', false, 'reason', 'missing_payment');
  end if;

  perform pg_advisory_xact_lock(hashtext('locker-pay'), hashtext(p_payment_id::text));
  perform set_config('kos.locker_officer', '1', true);

  v_size := public.kos_locker_payment_size(p);
  if v_size is null then
    return jsonb_build_object('ok', true, 'locker', false);
  end if;
  v_qty := public.kos_locker_payment_quantity(p, v_size);

  -- Already applied to a hold?
  select count(*)::int into v_applied
  from public.locker_holds
  where payment_id = p_payment_id and status = 'paid';

  if v_applied > 0 and v_applied >= v_qty then
    select coalesce(jsonb_agg(jsonb_build_object(
        'hold_id', h.id, 'locker_id', h.locker_id, 'locker_number', l.locker_number,
        'size', h.size, 'reason', 'already_applied') order by h.created_at), '[]'::jsonb)
      into v_claimed
    from public.locker_holds h
    join public.lockers l on l.id = h.locker_id
    where h.payment_id = p_payment_id and h.status = 'paid';
    return jsonb_build_object('ok', true, 'locker', true, 'duplicate', true, 'matched', true,
      'reason', 'already_applied', 'quantity', v_qty, 'claimed', v_applied,
      'locker_number', v_claimed->0->>'locker_number', 'lockers', v_claimed);
  end if;

  -- Already applied to a reservation before the map (keep that result).
  select count(*)::int into v_units_used
  from public.locker_reservations
  where payment_id = p_payment_id;
  if v_applied = 0 and v_units_used > 0 then
    select coalesce(jsonb_agg(jsonb_build_object(
        'reservation_id', r.id, 'locker_id', r.locker_id, 'locker_number', l.locker_number,
        'size', r.size, 'reason', 'already_applied') order by r.created_at, r.id), '[]'::jsonb)
      into v_claimed
    from public.locker_reservations r
    left join public.lockers l on l.id = r.locker_id
    where r.payment_id = p_payment_id;
    return jsonb_build_object('ok', true, 'locker', true, 'duplicate', true, 'matched', true,
      'reason', 'already_applied', 'quantity', v_qty, 'claimed', v_units_used,
      'locker_number', v_claimed->0->>'locker_number', 'lockers', v_claimed);
  end if;

  -- Already linked to a locker by an officer.
  if exists (select 1 from public.lockers l where l.payment_id = p_payment_id) then
    return jsonb_build_object('ok', true, 'locker', true, 'duplicate', true, 'matched', true, 'reason', 'already_applied');
  end if;

  select payer_email, payer_name, member_id, amount_cents
    into v_pay_email, v_pay_name, v_pay_member, v_amount
  from public.payments
  where id = p_payment_id;

  if coalesce(p->>'payer_email', '') <> '' then
    v_emails := array_append(v_emails, lower(btrim(p->>'payer_email')));
  end if;
  if v_pay_email is not null and not (lower(btrim(v_pay_email)) = any (v_emails)) then
    v_emails := array_append(v_emails, lower(btrim(v_pay_email)));
  end if;
  if jsonb_typeof(p->'payer_emails') = 'array' then
    for v_email in
      select lower(btrim(x)) from jsonb_array_elements_text(p->'payer_emails') as t(x)
      where position('@' in x) > 0
    loop
      if not (v_email = any (v_emails)) then v_emails := array_append(v_emails, v_email); end if;
    end loop;
  end if;
  if jsonb_typeof(p->'attendee_emails') = 'array' then
    for v_email in
      select lower(btrim(x)) from jsonb_array_elements_text(p->'attendee_emails') as t(x)
      where position('@' in x) > 0
    loop
      if not (v_email = any (v_emails)) then v_emails := array_append(v_emails, v_email); end if;
    end loop;
  end if;

  if v_pay_member is not null then
    v_members := array_append(v_members, v_pay_member);
  end if;
  foreach v_email in array v_emails loop
    select m.id into v_pay_member from public.members m
     where lower(btrim(coalesce(m.email, ''))) = v_email and m.merged_into is null
     order by m.id limit 1;
    if v_pay_member is not null and not (v_pay_member = any (v_members)) then
      v_members := array_append(v_members, v_pay_member);
    end if;
  end loop;

  perform public.kos_locker_expire_holds();

  -- 1) Active holds: member id first, then email. Oldest hold first. One hold per unit.
  for v_hold in
    select h.*
    from public.locker_holds h
    where h.status = 'active'
      and h.expires_at > now()
      and (v_size = 'unknown' or h.size = v_size)
      and (
        h.member_id = any (v_members)
        or lower(btrim(coalesce(h.holder_email, ''))) = any (v_emails)
      )
    order by
      case when h.member_id = any (v_members) then 0 else 1 end,
      h.created_at, h.id
    limit greatest(v_qty - v_applied, 0)
    for update of h skip locked
  loop
    v_result := public.kos_locker_apply_hold(v_hold.id, p_payment_id);
    if coalesce((v_result->>'ok')::boolean, false) then
      v_claimed := v_claimed || jsonb_build_array(v_result || jsonb_build_object('reason', 'hold_paid'));
      v_applied := v_applied + 1;
    end if;
  end loop;

  -- 2) Holds that ran out while the member paid: take the locker if it is still free.
  if v_applied < v_qty then
    for v_hold in
      select h.*
      from public.locker_holds h
      join public.lockers l on l.id = h.locker_id
      where h.status = 'expired'
        and h.expires_at > now() - interval '7 days'
        and (v_size = 'unknown' or h.size = v_size)
        and (
          h.member_id = any (v_members)
          or lower(btrim(coalesce(h.holder_email, ''))) = any (v_emails)
        )
        and (
          l.status = 'available'
          or (h.kind in ('renewal', 'pending') and l.member_id is not distinct from h.member_id)
        )
        and not exists (
          select 1 from public.locker_holds o
          where o.locker_id = h.locker_id and o.status = 'active' and o.expires_at > now()
        )
      order by h.expires_at desc, h.id
      limit greatest(v_qty - v_applied, 0)
      for update of h skip locked
    loop
      v_result := public.kos_locker_apply_hold(v_hold.id, p_payment_id);
      if coalesce((v_result->>'ok')::boolean, false) then
        v_claimed := v_claimed || jsonb_build_array(v_result || jsonb_build_object('reason', 'late_hold_paid'));
        v_applied := v_applied + 1;
      end if;
    end loop;
  end if;

  -- 3) Renewal saved on a locker the member already holds (old Renew button).
  if v_applied < v_qty then
    for v_res in
      select r.*
      from public.locker_reservations r
      join public.lockers l on l.id = r.locker_id
      where r.payment_id is null
        and r.paid_at is null
        and r.status in ('queued', 'assigned')
        and coalesce(r.is_renewal, false)
        and r.locker_id is not null
        and (v_size = 'unknown' or r.size = v_size or l.size = r.size)
        and (
          lower(btrim(coalesce(r.requester_email, ''))) = any (v_emails)
          or r.member_id = any (v_members)
        )
        and public.kos_locker_is_mine(l, r.member_id, lower(btrim(coalesce(r.requester_email, ''))))
      order by r.created_at, r.id
      limit greatest(v_qty - v_applied, 0)
      for update of r skip locked
    loop
      v_holder := coalesce(nullif(btrim(coalesce(p->>'payer_name', '')), ''), nullif(btrim(coalesce(v_pay_name, '')), ''));
      update public.locker_reservations
         set payment_id = p_payment_id, status = 'assigned'
       where id = v_res.id;
      update public.lockers
         set payment_id = p_payment_id, payment_unverified = false, status = 'assigned'
       where id = v_res.locker_id
       returning locker_number into v_number;
      v_claimed := v_claimed || jsonb_build_array(jsonb_build_object(
        'reservation_id', v_res.id, 'locker_id', v_res.locker_id, 'locker_number', v_number,
        'size', v_res.size, 'reason', 'paid_existing'));
      v_applied := v_applied + 1;
    end loop;
  end if;

  if v_applied > 0 then
    -- A credit that was waiting on the exceptions list is now used.
    update public.locker_payment_exceptions
       set status = 'resolved', resolved_at = now()
     where payment_id = p_payment_id and status = 'open';
    v_reason := v_claimed->0->>'reason';
    return jsonb_build_object(
      'ok', true, 'locker', true, 'matched', true,
      'reason', v_reason,
      'locker_number', v_claimed->0->>'locker_number',
      'size', v_size, 'quantity', v_qty, 'claimed', v_applied,
      'lockers', v_claimed
    );
  end if;

  -- 4) No hold matched. Do not assign the next open locker. Officers decide.
  insert into public.locker_payment_exceptions (payment_id, member_id, size, reason)
  values (
    p_payment_id,
    v_members[1],
    v_size,
    case
      when exists (
        select 1 from public.locker_holds h
        where h.status in ('expired', 'released', 'late')
          and (h.member_id = any (v_members) or lower(btrim(coalesce(h.holder_email, ''))) = any (v_emails))
      ) then 'hold_expired_or_released'
      else 'no_matching_hold'
    end
  )
  on conflict (payment_id) do nothing;

  return jsonb_build_object(
    'ok', true, 'locker', true, 'matched', false,
    'reason', 'exception',
    'size', v_size, 'quantity', v_qty, 'claimed', 0
  );
end;
$fn$;

revoke all on function public.kos_claim_locker_from_payment(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.kos_claim_locker_from_payment(uuid, jsonb) to service_role;


-- ---------------------------------------------------------------------------
-- 8) Officer map, holds, exceptions
-- ---------------------------------------------------------------------------
create or replace function public.officer_locker_map()
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $fn$
declare
  v_board jsonb;
  v_lockers jsonb;
  v_holds jsonb;
  v_exceptions jsonb;
begin
  if not public.kos_can_manage_lockers() then
    return jsonb_build_object('ok', false, 'message', 'Officers only.');
  end if;
  perform public.kos_locker_expire_holds();
  v_board := public.officer_locker_board();
  if coalesce((v_board->>'ok')::boolean, false) = false then
    return v_board;
  end if;

  select coalesce(jsonb_agg(
      b.item || jsonb_build_object(
        'bank', l.bank,
        'grid_row', l.grid_row,
        'grid_col', l.grid_col,
        'col_span', l.col_span,
        'row_span', l.row_span,
        'pending_until', l.pending_until,
        'pending_overdue', l.status = 'pending_payment' and l.pending_until is not null and l.pending_until <= now(),
        'hold', case when h.id is null then null else jsonb_build_object(
          'id', h.id,
          'kind', h.kind,
          'expires_at', h.expires_at,
          'holder_name', coalesce(public.kos_locker_person_name(h.member_id, null), h.holder_email, 'Member'),
          'from_locker_number', f.locker_number
        ) end
      ) order by l.bank, l.grid_col, l.grid_row), '[]'::jsonb)
    into v_lockers
  from jsonb_array_elements(v_board->'lockers') as b(item)
  join public.lockers l on l.id = (b.item->>'id')::uuid
  left join public.locker_holds h on h.locker_id = l.id and h.status = 'active' and h.expires_at > now()
  left join public.lockers f on f.id = h.renew_from_locker_id;

  select coalesce(jsonb_agg(jsonb_build_object(
      'id', h.id,
      'locker_number', l.locker_number,
      'size', h.size,
      'kind', h.kind,
      'expires_at', h.expires_at,
      'holder_name', coalesce(public.kos_locker_person_name(h.member_id, null), h.holder_email, 'Member')
    ) order by h.expires_at), '[]'::jsonb)
    into v_holds
  from public.locker_holds h
  join public.lockers l on l.id = h.locker_id
  where h.status = 'active' and h.expires_at > now();

  select coalesce(jsonb_agg(jsonb_build_object(
      'id', e.id,
      'payment_id', e.payment_id,
      'size', e.size,
      'reason', e.reason,
      'created_at', e.created_at,
      'paid_at', p.created_at,
      'amount_cents', p.amount_cents,
      'payer_name', p.payer_name,
      'payer_email', p.payer_email,
      'member_name', public.kos_locker_person_name(coalesce(e.member_id, p.member_id), p.payer_name),
      'description', p.description
    ) order by p.created_at), '[]'::jsonb)
    into v_exceptions
  from public.locker_payment_exceptions e
  join public.payments p on p.id = e.payment_id
  where e.status = 'open'
    and (
      not exists (select 1 from public.lockers l where l.payment_id = e.payment_id)
      or (select count(*) from public.lockers l where l.payment_id = e.payment_id)
         < public.kos_locker_payment_units(p.amount_cents, public.kos_locker_payment_size_safe(p.description, p.amount_cents, p.raw))
    );

  -- Paid locker payments never linked to a locker or reservation, including
  -- payments from before the map, show as exceptions too.
  select v_exceptions || coalesce(jsonb_agg(jsonb_build_object(
      'id', null,
      'payment_id', p.id,
      'size', public.kos_locker_payment_size_safe(p.description, p.amount_cents, p.raw),
      'reason', 'unlinked_payment',
      'paid_at', p.created_at,
      'amount_cents', p.amount_cents,
      'payer_name', p.payer_name,
      'payer_email', p.payer_email,
      'member_name', public.kos_locker_person_name(p.member_id, p.payer_name),
      'description', p.description
    ) order by p.created_at), '[]'::jsonb)
    into v_exceptions
  from public.payments p
  where lower(coalesce(p.status, '')) in ('succeeded', 'paid', 'complete', 'completed')
    and public.kos_locker_payment_size_safe(p.description, p.amount_cents, p.raw) in ('small', 'large', 'unknown')
    and not exists (select 1 from public.lockers l where l.payment_id = p.id)
    and not exists (select 1 from public.locker_reservations r where r.payment_id = p.id and r.status <> 'cancelled')
    and not exists (select 1 from public.locker_holds h where h.payment_id = p.id and h.status = 'paid')
    and not exists (select 1 from public.locker_payment_exceptions e where e.payment_id = p.id);

  return jsonb_build_object(
    'ok', true,
    'lockers', v_lockers,
    'holds', v_holds,
    'exceptions', v_exceptions,
    'server_now', now()
  );
end;
$fn$;

create or replace function public.officer_locker_release_hold(p_hold_id uuid)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $fn$
declare
  v_number text;
begin
  if not public.kos_can_manage_lockers() then
    return jsonb_build_object('ok', false, 'message', 'Officers only.');
  end if;
  update public.locker_holds h
     set status = 'released', updated_at = now()
    from public.lockers l
   where h.id = p_hold_id
     and l.id = h.locker_id
     and h.status = 'active'
  returning l.locker_number into v_number;
  if v_number is null then
    return jsonb_build_object('ok', false, 'message', 'That hold is no longer active.');
  end if;
  return jsonb_build_object('ok', true, 'locker_number', v_number, 'message', 'Released the hold on ' || v_number || '.');
end;
$fn$;

create or replace function public.officer_locker_resolve_exception(p_payment_id uuid, p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $fn$
begin
  if not public.kos_can_manage_lockers() then
    return jsonb_build_object('ok', false, 'message', 'Officers only.');
  end if;
  insert into public.locker_payment_exceptions (payment_id, reason, status, note, resolved_at)
  values (p_payment_id, 'officer_resolved', 'resolved', left(p_note, 500), now())
  on conflict (payment_id) do update
    set status = 'resolved', resolved_at = now(),
        note = coalesce(left(excluded.note, 500), public.locker_payment_exceptions.note);
  return jsonb_build_object('ok', true, 'message', 'Marked resolved.');
end;
$fn$;

-- ---------------------------------------------------------------------------
-- 9) Grants
-- ---------------------------------------------------------------------------
revoke all on function public.kos_locker_expire_holds() from public, anon, authenticated;
revoke all on function public.kos_locker_credits(uuid, text[]) from public, anon, authenticated;
revoke all on function public.kos_locker_apply_hold(uuid, uuid) from public, anon, authenticated;
revoke all on function public.kos_locker_my_emails(uuid) from public, anon, authenticated;
revoke all on function public.lockers_pending_deadline() from public, anon, authenticated;
revoke all on function public.lockers_limit_member_lockers() from public, anon, authenticated;

revoke all on function public.member_locker_map() from public, anon;
revoke all on function public.member_hold_locker(uuid, uuid) from public, anon;
revoke all on function public.member_release_locker_hold(uuid) from public, anon;
grant execute on function public.member_locker_map() to authenticated;
grant execute on function public.member_hold_locker(uuid, uuid) to authenticated;
grant execute on function public.member_release_locker_hold(uuid) to authenticated;

revoke all on function public.officer_locker_map() from public, anon;
revoke all on function public.officer_locker_release_hold(uuid) from public, anon;
revoke all on function public.officer_locker_resolve_exception(uuid, text) from public, anon;
grant execute on function public.officer_locker_map() to authenticated;
grant execute on function public.officer_locker_release_hold(uuid) to authenticated;
grant execute on function public.officer_locker_resolve_exception(uuid, text) to authenticated;

