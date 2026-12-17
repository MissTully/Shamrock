// Van pools: a paid van sells seats on its own Zeffy campaign; a free van ($0) takes
// reservations in the Hub. Officer controls live in the Parade tab's Van Pools card.
// Mock data only. Nothing here talks to Supabase or Zeffy.
const { test, expect } = require("./kos-fixtures");
const { watchPage, assertHealthy, unlockMemberHub } = require("./helpers");
const fs = require("fs");
const path = require("path");

const SHOTS = process.env.VANPOOL_SHOTS || "";
const MOCK_NOTE = "Mock data for preview only. These are not real vans, riders, or Zeffy links.";

function memberVans() {
  return {
    mockNote: MOCK_NOTE,
    vans: [
      {
        id: "van-a", van_name: "Mock Tram A", event_name: "Mock Children's Parade",
        departure_at: "2027-01-23T18:30:00.000Z", pickup_location: "Mock Lot, 100 Example St",
        price_cents: 1000, is_free: false, payment_url: "https://www.zeffy.com/en-US/ticketing/mock-tram-a",
        capacity: 30, status: "open", notes: "Mock note: bring water.", priority_driver: true,
        seats_taken: 12, seats_left: 18, driver_display: null, driver_needed: true, i_am_driver: false,
        my_paid_seats: 2, my_reserved_seats: 0, my_driver_offer: null
      },
      {
        id: "van-free", van_name: "Mock Free Van", event_name: "Mock Children's Parade",
        departure_at: "2027-01-23T18:45:00.000Z", pickup_location: "Mock Lot, 100 Example St",
        price_cents: 0, is_free: true, payment_url: null,
        capacity: 12, status: "open", notes: "", priority_driver: true,
        seats_taken: 9, seats_left: 3, driver_display: "Mock Driver", driver_needed: false, i_am_driver: false,
        my_paid_seats: 0, my_reserved_seats: 0, my_driver_offer: null
      },
      {
        id: "van-full", van_name: "Mock Tram B", event_name: "Mock Children's Parade",
        departure_at: "2027-01-23T19:00:00.000Z", pickup_location: "Mock Lot, 100 Example St",
        price_cents: 1000, is_free: false, payment_url: "https://www.zeffy.com/en-US/ticketing/mock-tram-b",
        capacity: 30, status: "open", notes: "", priority_driver: true,
        seats_taken: 30, seats_left: 0, driver_display: "Mock Driver Two", driver_needed: false, i_am_driver: false,
        my_paid_seats: 0, my_reserved_seats: 0, my_driver_offer: null
      }
    ]
  };
}

function officerVans() {
  return {
    ok: true,
    mockNote: MOCK_NOTE,
    events: [{ id: "ev-child", name: "Mock Children's Parade", start_time: "2027-01-23T20:30:00.000Z", event_type: "parade" }],
    members: [{ id: "m-1", name: "Mock Member One" }, { id: "m-2", name: "Mock Member Two" }],
    exceptions: [
      { id: "x-1", van_name: "Mock Tram A", payer_name: "Mock Payer", payer_email: "mock.payer@example.com", seats: 2, amount_cents: 2000, reason: "van_full" }
    ],
    vans: [
      {
        id: "van-a", van_name: "Mock Tram A", event_id: "ev-child", event_name: "Mock Children's Parade",
        departure_at: "2027-01-23T18:30:00.000Z", pickup_location: "Mock Lot, 100 Example St",
        capacity: 30, price_cents: 1000, payment_url: "https://www.zeffy.com/en-US/ticketing/mock-tram-a",
        status: "draft", notes: "", priority_driver: true, driver_member_id: null, driver_name: null, driver_display: null,
        seats_taken: 2, seats_paid: 2,
        riders: [
          { id: "r-1", rider_name: "Mock Rider One", rider_email: "mock.one@example.com", seats: 2, paid: true, status: "paid", amount_cents: 2000, payment_reference: "mock-pay-1" }
        ],
        driver_offers: [{ id: "o-1", member_id: "m-2", member_name: "Mock Member Two", status: "offered", note: "Mock note" }]
      },
      {
        id: "van-free", van_name: "Mock Free Van", event_id: "ev-child", event_name: "Mock Children's Parade",
        departure_at: "2027-01-23T18:45:00.000Z", pickup_location: "Mock Lot, 100 Example St",
        capacity: 12, price_cents: 0, payment_url: null,
        status: "open", notes: "", priority_driver: true, driver_member_id: "m-1", driver_name: null, driver_display: "Mock Member One",
        driver_clover_status: "pending", seats_taken: 3, seats_paid: 0,
        riders: [
          { id: "r-2", rider_name: "Mock Rider Two", rider_email: "mock.two@example.com", seats: 3, paid: false, status: "reserved", amount_cents: null, payment_reference: null }
        ],
        driver_offers: []
      }
    ]
  };
}

async function openParadeAsOfficer(page) {
  await unlockMemberHub(page, { role: { officer: true, canManageEvents: true, toolKeys: ["parade_security", "vanpools"] } });
  await page.locator('[data-hub-tab="parade"]').click();
  await page.evaluate((data) => { window.__kosHubSetVanpools(data.m); window.__kosHubSetOfficerVanpools(data.o); },
    { m: memberVans(), o: officerVans() });
}

async function shot(page, locator, name) {
  if (!SHOTS) return;
  fs.mkdirSync(SHOTS, { recursive: true });
  await page.evaluate(() => {
    var css = document.getElementById("shotPrep");
    if (!css) { css = document.createElement("style"); css.id = "shotPrep"; document.head.appendChild(css); }
    css.textContent = [
      "#hubTabs, .kos-float, #kosTune, #kreweMusic, .krewe-music, [id^=kreweMusic] { visibility: hidden !important; }",
      "body, #hubRoot, #memberContent, .hub-panel, #hubOfficer, #hubParade {",
      "overflow: visible !important; height: auto !important; max-height: none !important;",
      "}"
    ].join("");
    document.querySelectorAll("*").forEach(function (el) { if (el.scrollTop) el.scrollTop = 0; });
    window.scrollTo(0, 0);
  });
  await locator.screenshot({ path: path.join(SHOTS, name) });
  await page.evaluate(() => { var css = document.getElementById("shotPrep"); if (css) css.remove(); });
}

test("Member Hub van pools card shows an empty state", async ({ page }) => {
  const report = watchPage(page);
  await unlockMemberHub(page);
  await page.locator('[data-hub-tab="parade"]').click();
  await page.evaluate(() => window.__kosHubSetVanpools({ vans: [] }));
  const card = page.locator("#vanCard");
  await expect(card).toBeVisible();
  await expect(card).toContainText("No van pools posted yet.");
  await expect(card.locator("form")).toHaveCount(0);
  assertHealthy(expect, report, "van pools empty");
});

test("Member van card: a paid van links to its own Zeffy campaign, a free van reserves in the Hub", async ({ page }) => {
  const report = watchPage(page);
  await unlockMemberHub(page, { role: { officer: false, canManageEvents: false, toolKeys: [] } });
  await page.locator('[data-hub-tab="parade"]').click();
  await page.evaluate((data) => window.__kosHubSetVanpools(data), memberVans());
  const card = page.locator("#vanCard");
  const a = card.locator('[data-van-id="van-a"]');
  const free = card.locator('[data-van-id="van-free"]');
  const full = card.locator('[data-van-id="van-full"]');
  await expect(card).toContainText(MOCK_NOTE);
  // Members never get officer controls.
  await expect(card.locator("#vanOfficerDesk")).toHaveCount(0);
  await expect(a).toContainText("Sat, Jan 23, 2027, 1:30 PM ET");
  await expect(a).toContainText("Pickup: Mock Lot, 100 Example St");
  await expect(a).toContainText("$10 per seat");
  await expect(a).toContainText("18 of 30 seats left");
  await expect(a).toContainText("You have 2 paid seats on this van.");
  await expect(a.locator("a.vp-buy")).toHaveText("Buy a seat on Zeffy");
  await expect(a.locator("a.vp-buy")).toHaveAttribute("href", "https://www.zeffy.com/en-US/ticketing/mock-tram-a");
  await expect(a.locator(".vp-reserve")).toHaveCount(0);
  await expect(a).toContainText("Driver needed");
  await expect(a).toContainText("+60 Clovers priority shift");
  await expect(a.locator(".vp-volunteer")).toHaveText("Volunteer to drive");

  await expect(free).toContainText("Price: Free");
  await expect(free).toContainText("3 of 12 seats left");
  await expect(free.locator("a.vp-buy")).toHaveCount(0);
  await expect(free.locator(".vp-reserve")).toHaveText("Reserve a free seat");

  await expect(full).toContainText("Sold out");
  await expect(full.locator("a.vp-buy")).toHaveCount(0);
  await expect(full).toContainText("Driver: Mock Driver Two");
  await expect(card).not.toContainText("Riders:");
  expect((await card.innerText()).includes("\u2014")).toBe(false);
  await shot(page, card, "member-card-desktop.png");

  // Free seat is confirmed right away, and the member can cancel it.
  await free.locator(".vp-seat-count").selectOption("2");
  await free.locator(".vp-reserve").click();
  await expect(free).toContainText("Your 2 seats are reserved. See you at pickup.");
  await expect(free).toContainText("You have 2 reserved seats on this van.");
  await expect(free).toContainText("1 of 12 seats left");
  await expect(free.locator(".vp-cancel-seat")).toHaveText("Cancel my seats");
  await shot(page, free, "member-free-seat-reserved-desktop.png");
  page.once("dialog", (d) => d.accept());
  await free.locator(".vp-cancel-seat").click();
  await expect(free).toContainText("Your seat was cancelled.");
  await expect(free).toContainText("3 of 12 seats left");

  await a.locator(".vp-volunteer").click();
  await expect(a).toContainText("You offered to drive. An officer will confirm.");

  await page.evaluate((data) => window.__kosHubSetVanpools(data), memberVans());
  await page.setViewportSize({ width: 390, height: 844 });
  await card.scrollIntoViewIfNeeded();
  await expect(card.locator('[data-van-id="van-a"] a.vp-buy')).toBeVisible();
  await expect(card.locator('[data-van-id="van-free"] .vp-reserve')).toBeVisible();
  await shot(page, card, "member-card-phone.png");
  assertHealthy(expect, report, "van pools member");
});

test("Parade tab Van Pools card gives officers the controls, the manifest, and confirm before opening", async ({ page }) => {
  const report = watchPage(page);
  await openParadeAsOfficer(page);
  const card = page.locator("#vanCard");
  const desk = card.locator("#vanOfficerDesk");
  await expect(desk).toBeVisible();
  await expect(desk).toContainText("Officer controls");
  await expect(desk).toContainText("Post a van");
  await expect(desk.locator("#vpCap")).toHaveValue("30");
  await expect(desk.locator("#vpPrice")).toHaveValue("10");
  await expect(desk.locator('label[for="vpPrice"]')).toHaveText("Ticket price per seat ($)");
  await expect(desk).toContainText("Set $0 for a free van.");
  await expect(desk.locator('label[for="vpWhen"]')).toHaveText("Departure date and time (ET)");
  await expect(desk.locator("#vpEvent")).toContainText("Mock Children's Parade");
  await expect(desk.locator("#vpDriver")).toContainText("Mock Member One");
  const a = desk.locator('[data-officer-van="van-a"]');
  const free = desk.locator('[data-officer-van="van-free"]');
  await expect(a.locator(".vp-manifest")).toContainText("Mock Rider One");
  await expect(a.locator(".vp-manifest")).toContainText("Paid on Zeffy");
  await expect(free).toContainText("Free (members reserve in the Hub)");
  await expect(free).toContainText("Not needed for a free van");
  await expect(free.locator(".vp-manifest")).toContainText("Reserved in the Hub");
  await expect(desk.locator(".vp-exceptions")).toContainText("Van was full");
  // The member view still sits above the officer controls in the same card.
  await expect(card.locator('#vanList [data-van-id="van-free"] .vp-reserve')).toBeVisible();
  await shot(page, card, "parade-card-officer-desktop.png");

  // Open asks for a confirmation that lists name, date and time, pickup, price, and link.
  let dialogText = "";
  page.once("dialog", async (d) => { dialogText = d.message(); await d.dismiss(); });
  await a.locator(".vp-open").click();
  await expect.poll(() => dialogText).toContain("Name: Mock Tram A");
  expect(dialogText).toContain("Date and time: Sat, Jan 23, 2027, 1:30 PM ET");
  expect(dialogText).toContain("Pickup location: Mock Lot, 100 Example St");
  expect(dialogText).toContain("Price: $10 per seat");
  expect(dialogText).toContain("Zeffy link: https://www.zeffy.com/en-US/ticketing/mock-tram-a");
  await expect(a).toContainText("Draft");
  page.once("dialog", (d) => d.accept());
  await a.locator(".vp-open").click();
  await expect(desk.locator('[data-officer-van="van-a"]')).toContainText("Selling seats");

  // A paid van without a link can not open. A free van opens without one.
  await desk.locator("#vpName").fill("Mock Tram C");
  await desk.locator("#vpSave").click();
  await expect(desk).toContainText("Van saved.");
  await desk.locator(".vp-card", { hasText: "Mock Tram C" }).locator(".vp-open").click();
  await expect(desk.locator("#vpOfficerMsg")).toContainText("Zeffy campaign link (or set the price to $0)");
  await desk.locator("#vpName").fill("Mock Free Van Two");
  await desk.locator("#vpWhen").fill("2027-01-23T13:15");
  await desk.locator("#vpPickup").fill("Mock Lot, 100 Example St");
  await desk.locator("#vpPrice").fill("0");
  await desk.locator("#vpSave").click();
  await expect(desk).toContainText("Van saved.");
  let freeText = "";
  page.once("dialog", async (d) => { freeText = d.message(); await d.accept(); });
  await desk.locator(".vp-card", { hasText: "Mock Free Van Two" }).locator(".vp-open").click();
  await expect.poll(() => freeText).toContain("Price: Free");
  expect(freeText).toContain("Zeffy link: Not needed for a free van");
  expect(freeText).toContain("Reserve a free seat");
  await expect(desk.locator(".vp-card", { hasText: "Mock Free Van Two" })).toContainText("Selling seats");

  // Confirming a driver queues the 60 Clover request for Approvals.
  await desk.locator('[data-officer-van="van-a"] .vp-offer[data-confirm="1"]').click();
  await expect(desk.locator('[data-officer-van="van-a"]')).toContainText("Driver: Mock Member Two");
  await expect(desk.locator('[data-officer-van="van-a"]')).toContainText("60 Clover request: pending");

  // Van Pools is not an Officer Desk tool any more.
  await expect(page.locator('#hubVanPools, [data-tool="tool:hubVanPools"]')).toHaveCount(0);

  await page.evaluate((data) => window.__kosHubSetOfficerVanpools(data), officerVans());
  await page.setViewportSize({ width: 390, height: 844 });
  await desk.scrollIntoViewIfNeeded();
  await expect(desk.locator("#vpSave")).toBeVisible();
  await shot(page, desk, "parade-card-officer-phone.png");
  assertHealthy(expect, report, "van pools officer");
});

test("Officer can change capacity, but not below the seats already taken", async ({ page }) => {
  const report = watchPage(page);
  await openParadeAsOfficer(page);
  const desk = page.locator("#vanOfficerDesk");
  await desk.locator('[data-officer-van="van-free"] .vp-edit').click();
  await expect(desk).toContainText("Edit van");
  await expect(desk.locator("#vpCap")).toHaveValue("12");
  await desk.locator("#vpCap").fill("2");
  await desk.locator("#vpSave").click();
  const msg = desk.locator("#vpOfficerMsg");
  await expect(msg).toContainText("This van already has 3 seats taken. Capacity can not go below 3.");
  await expect(desk.locator("#vpCap")).toHaveValue("2");
  await expect(desk.locator("#vpFormMsg")).toContainText("Capacity can not go below 3.");
  await shot(page, desk.locator("#vpForm"), "capacity-guard-desktop.png");
  await desk.locator("#vpCap").fill("20");
  await desk.locator("#vpSave").click();
  await expect(msg).toContainText("Van saved.");
  await expect(desk.locator('[data-officer-van="van-free"]')).toContainText("3 of 20 seats taken");

  // Paid to free keeps the paid seats and says so.
  await desk.locator('[data-officer-van="van-a"] .vp-edit').click();
  await desk.locator("#vpPrice").fill("0");
  await desk.locator("#vpSave").click();
  await expect(msg).toContainText("The 2 paid seats stay on the van. Turn off the Zeffy campaign");
  await expect(desk.locator('[data-officer-van="van-a"] .vp-manifest')).toContainText("Mock Rider One");

  await page.setViewportSize({ width: 390, height: 844 });
  await desk.locator('[data-officer-van="van-free"] .vp-edit').click();
  await desk.locator("#vpCap").fill("1");
  await desk.locator("#vpSave").click();
  await expect(msg).toContainText("Capacity can not go below 3.");
  await msg.scrollIntoViewIfNeeded();
  await shot(page, desk.locator("#vpForm"), "capacity-guard-phone.png");
  assertHealthy(expect, report, "van pools capacity");
});
