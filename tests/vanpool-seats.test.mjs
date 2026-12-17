import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const require = createRequire(import.meta.url);
const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const sql = readFileSync(join(root, "sql/kos_vanpool_seats.sql"), "utf8");
const js = readFileSync(join(root, "assets/kos-vanpools.js"), "utf8");
const desk = readFileSync(join(root, "assets/members-desk.js"), "utf8");
const html = readFileSync(join(root, "members.html"), "utf8");
const vp = require("../assets/kos-vanpools.js").kosVanpools;

test("van pool SQL is marked NOT APPLIED and is safe to re-run", () => {
  assert.match(sql.slice(0, 600), /NOT APPLIED/);
  assert.match(sql, /add column if not exists price_cents/);
  assert.match(sql, /create table if not exists public\.vanpool_driver_offers/);
  assert.match(sql, /create table if not exists public\.vanpool_payment_exceptions/);
  assert.doesNotMatch(sql, /\bcreate table public\./i);
  for (const m of sql.matchAll(/create policy (\w+) on ([\w.]+)/g)) {
    assert.ok(sql.includes("drop policy if exists " + m[1] + " on " + m[2]), "policy " + m[1] + " is dropped first");
  }
  for (const m of sql.matchAll(/create trigger (\w+)/g)) {
    assert.ok(sql.includes("drop trigger if exists " + m[1]), "trigger " + m[1] + " is dropped first");
  }
});

test("van payment links stay unique and never reuse an event ticket link", () => {
  assert.match(sql, /create unique index if not exists vanpools_payment_url_key/);
  assert.match(sql, /kos_vanpool_guard_payment_url/);
  assert.match(sql, /kos_event_guard_vanpool_url/);
});

test("Zeffy matching: van payments never fall through to an event RSVP", () => {
  const fe = sql.slice(sql.indexOf("CREATE OR REPLACE FUNCTION public.kos_find_event_for_payment"));
  assert.match(fe.slice(0, 1200), /kos_find_vanpool_for_payment\(p\) is not null then\s+return null;/);
  const rp = sql.slice(sql.indexOf("CREATE OR REPLACE FUNCTION public.kos_record_payment"));
  assert.match(rp, /v_vanpool := public\.kos_claim_vanpool_seats_from_payment\(v_id, p, v_member\);/);
  assert.match(rp, /'vanpool', v_vanpool/);
  assert.match(sql, /'van_full'/);
  assert.match(sql, /vanpool_payment_exceptions/);
});

test("driver bonus is a pending 60 Clover request, never an automatic award", () => {
  const trg = sql.slice(sql.indexOf("function public.kos_vanpool_driver_clover"), sql.indexOf("function public.kos_vanpool_driver_clover") + 4000);
  assert.match(trg, /'volunteer_priority'/);
  assert.match(trg, /60/);
  assert.match(trg, /'pending'/);
  assert.doesNotMatch(trg, /clover_ledger/);
});

test("ET helpers round trip and the open confirmation lists every fact", () => {
  assert.equal(vp._fromEtInput("2027-01-23T13:30"), "2027-01-23T18:30:00.000Z");
  assert.equal(vp._toEtInput("2027-01-23T18:30:00.000Z"), "2027-01-23T13:30");
  assert.equal(vp._whenEt("2027-01-23T18:30:00.000Z"), "Sat, Jan 23, 2027, 1:30 PM ET");
  const t = vp._openConfirmText({
    van_name: "Mock Tram", departure_at: "2027-01-23T18:30:00.000Z",
    pickup_location: "Mock Lot", price_cents: 1000, payment_url: "https://www.zeffy.com/en-US/ticketing/mock"
  });
  for (const line of ["Name: Mock Tram", "Date and time: Sat, Jan 23, 2027, 1:30 PM ET", "Pickup location: Mock Lot", "Price: $10 per seat", "Zeffy link: https://www.zeffy.com/en-US/ticketing/mock"]) {
    assert.ok(t.includes(line), line);
  }
});

test("van pool UI copy has no em dashes and no direct seat inserts", () => {
  assert.ok(!js.includes("\u2014"), "kos-vanpools.js");
  const block = html.slice(html.indexOf("/* ---------------- VAN POOLS"), html.indexOf("/* ---------------- DIRECTORY"));
  assert.ok(!block.includes("\u2014"));
  assert.doesNotMatch(block, /from\("vanpool_reservations"\)\.insert/);
  assert.match(html, /assets\/kos-vanpools\.js/);
});

test("Van pools officer controls live in the Parade tab, not the Officer Desk", () => {
  assert.doesNotMatch(desk, /hubVanPools/);
  assert.match(desk, /window\.kosVanpools\.setOfficerAccess\(vanOfficer\)/);
  assert.match(js, /getElementById\("vanCard"\)/);
  assert.match(js, /vanOfficerDesk/);
});

test("free vans: no Zeffy link needed, members reserve in the Hub, seats still capped", () => {
  assert.match(sql, /price_cents is not null and \(price_cents = 0 or payment_url is not null\)/);
  assert.match(sql, /create or replace function public\.member_reserve_vanpool_seat\(p_vanpool_id uuid, p_seats integer default 1\)/);
  assert.match(sql, /create or replace function public\.member_cancel_vanpool_seat\(p_vanpool_id uuid\)/);
  assert.match(sql, /Seats on this van are sold on Zeffy/);
  assert.match(sql, /'capacity_below_taken'/);
  const t = vp._openConfirmText({ van_name: "Mock Free", departure_at: "2027-01-23T18:30:00.000Z", pickup_location: "Mock Lot", price_cents: 0, payment_url: null });
  assert.ok(t.includes("Price: Free"));
  assert.ok(t.includes("Zeffy link: Not needed for a free van"));
});
