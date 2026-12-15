// Locker map: member map, holds with countdown and Release, credits, renewal switch,
// and the officer map with holds and payment exceptions. Mock data only.
// The live database is not read or written.
const { test, expect } = require("./kos-fixtures");
const { watchPage, assertHealthy, unlockMemberHub } = require("./helpers");

const LAYOUT = [
  ["LL1", "left", 1, 1, 1], ["LL2", "left", 1, 2, 1], ["LL3", "left", 1, 3, 1],
  ["LL4", "left", 2, 1, 1], ["LL5", "left", 2, 2, 1], ["LL6", "left", 2, 3, 1],
  ["RL1", "right", 1, 1, 3], ["RL2", "right", 1, 2, 3], ["RL3", "right", 1, 3, 3],
  ["RL4", "right", 4, 1, 3], ["RL5", "right", 4, 2, 3], ["RL6", "right", 4, 3, 3],
  ["RS1", "right", 1, 4, 1], ["RS4", "right", 2, 4, 1], ["RS7", "right", 3, 4, 2], ["RS10", "right", 5, 4, 1], ["RS13", "right", 6, 4, 1],
  ["RS2", "right", 1, 5, 1], ["RS5", "right", 2, 5, 1], ["RS8", "right", 3, 5, 2], ["RS11", "right", 5, 5, 1], ["RS14", "right", 6, 5, 1],
  ["RL7", "right", 1, 6, 3], ["RL8", "right", 4, 6, 3],
  ["RS3", "right", 1, 7, 1], ["RS6", "right", 2, 7, 1], ["RS9", "right", 3, 7, 2], ["RS12", "right", 5, 7, 1], ["RS15", "right", 6, 7, 1]
];

// Mock states for the member view.
const MEMBER_STATE = {
  LL6: "open", RL5: "open", RL6: "open", RL8: "open", RS7: "open", RS12: "open", RS13: "open", RS14: "open", RS15: "open",
  LL4: "comp", LL1: "taken", RS3: "taken", RS9: "taken", RS11: "taken",
  RL2: "held", RS5: "mine"
};

function idFor(n) { return "mock-" + n; }

function memberFixture(overrides) {
  const lockers = LAYOUT.map(([n, bank, row, col, span]) => ({
    id: idFor(n), locker_number: n, size: n.startsWith("RS") ? "small" : "large",
    bank, grid_row: row, grid_col: col, col_span: 1, row_span: span,
    state: MEMBER_STATE[n] || "taken", mine: MEMBER_STATE[n] === "mine"
  }));
  return Object.assign({
    ok: true, hold_minutes: 20, max_lockers: 2, my_locker_count: 1,
    lockers, holds: [], credits: { small: 1, large: 0 }
  }, overrides || {});
}

const OFFICER_STATUS = {
  LL6: "available", RL5: "available", RL6: "available", RL8: "available", RS7: "available", RS12: "available", RS13: "available", RS14: "available", RS15: "available",
  LL4: "comp", LL1: "pending_payment", RS3: "pending_payment", RS9: "pending_payment", RS11: "pending_payment"
};
const MOCK_NAMES = {
  LL1: "Mock Holder A", LL2: "Mock Holder B", LL3: "Mock Holder C", LL4: "Parade Comp", LL5: "Mock Holder D",
  RL1: "Mock Holder E", RL2: "Mock Holder F", RL3: "Mock Holder G", RL4: "Mock Holder H", RL7: "Mock Holder I",
  RS1: "Mock Holder J", RS2: "Mock Holder K", RS3: "Mock Holder L", RS4: "Mock Holder M", RS5: "Mock Holder N",
  RS6: "Mock Holder O", RS8: "Mock Holder P", RS9: "Mock Holder Q", RS10: "Mock Holder R", RS11: "Mock Holder S"
};

function officerFixture() {
  const soon = new Date(Date.now() + 12 * 60 * 1000).toISOString();
  const lockers = LAYOUT.map(([n, bank, row, col, span]) => {
    const status = OFFICER_STATUS[n] || "assigned";
    return {
      id: idFor(n), locker_number: n, size: n.startsWith("RS") ? "small" : "large",
      bank, grid_row: row, grid_col: col, col_span: 1, row_span: span, status,
      holder_name: status === "available" ? null : MOCK_NAMES[n],
      pending_until: status === "pending_payment" ? new Date(Date.now() + (n === "RS3" ? -86400000 : 5 * 86400000)).toISOString() : null,
      pending_overdue: n === "RS3",
      hold: n === "RL5" ? { id: "hold-rl5", kind: "new", expires_at: soon, holder_name: "Mock Member T" } : null
    };
  });
  return {
    ok: true, lockers,
    holds: [{ id: "hold-rl5", locker_number: "RL5", size: "large", kind: "new", expires_at: soon, holder_name: "Mock Member T" }],
    exceptions: [{ id: "ex-1", payment_id: "pay-mock-1", size: "small", reason: "no_matching_hold", paid_at: "2026-11-29T21:05:08Z", amount_cents: 7500, payer_name: "Mock Payer U" }]
  };
}

async function openMemberCard(page) {
  await unlockMemberHub(page);
  await page.locator('[data-hub-tab="parade"]').click();
  await expect(page.locator("#deskTravel #lockerCard")).toBeVisible();
}

test("Member locker map follows the bank layout, hides names, and blocks taken and comp lockers", async ({ page }) => {
  const report = watchPage(page);
  await openMemberCard(page);
  await page.evaluate((fx) => { window.kosPaintLockerMapFixture(fx, null); }, memberFixture());
  const map = page.locator("#lockerMap");
  await expect(map.locator(".lm-cell")).toHaveCount(29);
  await expect(map.locator(".lm-bank-left .lm-cell")).toHaveCount(6);
  await expect(map.locator(".lm-bank-right .lm-cell")).toHaveCount(23);
  await expect(map.locator("button.lm-open")).toHaveCount(9);
  await expect(map.locator(".lm-comp")).toHaveText(/LL4/);
  await expect(map.locator('[data-map-locker="mock-LL4"]')).toHaveCount(0);
  await expect(map.locator('[data-map-locker="mock-LL1"]')).toHaveCount(0);
  await expect(map.locator(".lm-taken")).toHaveCount(17);
  await expect(map.locator('[data-map-locker="mock-RS5"]')).toHaveCount(1);
  await expect(map).not.toContainText("Mock");
  await expect(page.locator("#lockerCreditNote")).toContainText("1 small");
  await expect(page.locator("#lockerIntro")).not.toContainText("next open locker");
  assertHealthy(expect, report, "member locker map");
});

test("Member holds an open locker, sees the countdown and Release, and a credit is claimed", async ({ page }) => {
  await openMemberCard(page);
  const fx = memberFixture();
  await page.evaluate((f) => {
    window.__kosCalls = [];
    window.__kosSb = {
      auth: { getSession: async () => ({ data: { session: { user: { id: "mock-user" } } } }) },
      from() {
        const b = { order() { return b; }, eq() { return b; }, then(r) { return Promise.resolve({ data: [], error: null }).then(r); } };
        return { select() { return b; } };
      },
      rpc: async (name, args) => {
        window.__kosCalls.push({ name, args });
        if (name === "member_locker_map") return { data: window.__kosMap, error: null };
        if (name === "member_hold_locker") {
          const credit = window.__kosMap.credits.small > 0;
          if (credit) {
            window.__kosMap = Object.assign({}, window.__kosMap, { credits: { small: 0, large: 0 },
              lockers: window.__kosMap.lockers.map((l) => l.id === args.p_locker_id ? Object.assign({}, l, { state: "mine", mine: true }) : l) });
            return { data: { ok: true, paid: true, credit: true, locker_number: "RS7", message: "Your earlier payment covers RS7. It is yours, and you do not need to pay again." }, error: null };
          }
          const exp = new Date(Date.now() + 20 * 60 * 1000).toISOString();
            window.__kosMap = Object.assign({}, window.__kosMap, {
              holds: [{ id: "hold-rl6", locker_id: "mock-RL6", locker_number: "RL6", size: "large", kind: "new", expires_at: exp }],
              lockers: window.__kosMap.lockers.map((l) => l.locker_number === "RL6" ? Object.assign({}, l, { state: "my_hold" }) : l)
            });
            return { data: { ok: true, paid: false, hold_id: "hold-rl6", message: "RL6 is on hold for 20 minutes." }, error: null };
        }
        if (name === "member_release_locker_hold") return { data: { ok: true, message: "Released RL6." }, error: null };
        if (name === "locker_availability") return { data: { small: 5, large: 4 }, error: null };
        return { data: null, error: null };
      }
    };
    window.__kosMap = f;
    window.kosPaintLockerMapFixture(f, null);
  }, fx);

  await page.locator('[data-map-locker="mock-RS7"]').dispatchEvent('click');
  await expect(page.locator("#lockerMapPick")).toContainText("Hold RS7");
  await page.locator('[data-map-hold="mock-RS7"]').dispatchEvent('click');
  await expect(page.locator("#lockerMapMsg")).toContainText("do not need to pay again");
  await expect(page.locator("#lockerCreditNote")).toBeHidden();

  // Now hold RL6 with a payment needed.
  await page.evaluate(() => {
    const exp = new Date(Date.now() + 20 * 60 * 1000).toISOString();
    window.__kosMap = Object.assign({}, window.__kosMap, {
      holds: [{ id: "hold-rl6", locker_id: "mock-RL6", locker_number: "RL6", size: "large", kind: "new", expires_at: exp }],
      lockers: window.__kosMap.lockers.map((l) => l.locker_number === "RL6" ? Object.assign({}, l, { state: "my_hold" }) : l)
    });
  });
  await page.locator('[data-map-locker="mock-RL6"]').dispatchEvent('click');
  await page.locator('[data-map-hold="mock-RL6"]').dispatchEvent('click');
  const bar = page.locator("#lockerHoldBar");
  await expect(bar).toBeVisible();
  await expect(bar).toContainText("Hold on RL6");
  await expect(bar.locator("[data-hold-timer]")).toHaveText(/^(20:00|19:5\d)$/);
  await expect(bar.getByRole("link", { name: "Pay $200 on Zeffy" })).toHaveAttribute("href", "https://www.zeffy.com/en-US/ticketing/krewe-locker-rental-large");
  await bar.getByRole("button", { name: "Release" }).dispatchEvent("click");
  await expect.poll(async () => page.evaluate(() => window.__kosCalls.some((c) => c.name === "member_release_locker_hold" && c.args.p_hold_id === "hold-rl6"))).toBe(true);
});

test("Renewing from the map can keep the locker or switch to an open locker of the same size", async ({ page }) => {
  await openMemberCard(page);
  await page.evaluate((f) => {
    window.__kosCalls = [];
    window.__kosSb = {
      rpc: async (name, args) => {
        window.__kosCalls.push({ name, args });
        if (name === "member_locker_map") return { data: f, error: null };
        if (name === "member_hold_locker") return { data: { ok: true, paid: false, message: "On hold." }, error: null };
        return { data: null, error: null };
      }
    };
    window.kosPaintLockerMapFixture(f, null);
  }, memberFixture({ credits: { small: 0, large: 0 } }));
  await page.locator('[data-map-locker="mock-RS5"]').dispatchEvent('click');
  await expect(page.locator("#lockerMapPick")).toContainText("RS5 is your locker");
  await page.locator('[data-map-switch="mock-RS5"]').dispatchEvent('click');
  await expect(page.locator("#lockerMapPick")).toContainText("Switching from RS5");
  await expect(page.locator('[data-map-locker="mock-RL6"]')).toHaveCount(0);
  await page.locator('[data-map-locker="mock-RS12"]').dispatchEvent('click');
  await page.locator('[data-map-hold="mock-RS12"]').dispatchEvent('click');
  await expect.poll(async () => page.evaluate(() => {
    const c = window.__kosCalls.find((x) => x.name === "member_hold_locker");
    return c ? c.args.p_locker_id + "|" + c.args.p_renew_from : "";
  })).toBe("mock-RS12|mock-RS5");
});

test("Officer map shows holds, flags pending lockers past the deadline, lists exceptions, and opens the locker window", async ({ page }) => {
  await unlockMemberHub(page, { role: { officer: true, canManageEvents: true } });
  await page.locator('[data-hub-tab="officer"]').click();
  await page.evaluate(() => { if (typeof window.kosPaintLockerOfficer === "function") window.kosPaintLockerOfficer({ lockers: [], waiting: [], summary: [] }); });
  await page.locator('#deskOff-gear [data-tool="tool:hubLockers"]').click();
  await page.evaluate((fx) => {
    window.__kosOfficerFixture = fx;
    window.__kosSb = Object.assign({}, window.__kosSb || {}, {
      rpc: async (name) => {
        if (name === "officer_locker_map") return { data: fx, error: null };
        if (name === "officer_locker_detail") return { data: { ok: false, message: "Preview" }, error: null };
        return { data: null, error: null };
      }
    });
    window.kosPaintLockerMapFixture(null, fx);
  }, officerFixture());
  const box = page.locator("#hubLockerMapBox");
  await expect(box.locator(".lm-cell")).toHaveCount(29);
  await expect(box.locator(".lm-overdue")).toHaveCount(1);
  await expect(box.locator(".lm-overdue")).toContainText("RS3");
  await expect(box.locator("#hubLockerHolds")).toContainText("RL5");
  await expect(page.locator("#hubLockerMapBox [data-officer-release-hold]")).toHaveCount(1);
  await expect(page.locator("#hubLockerExceptions")).toContainText("Mock Payer U");
  await expect(page.locator("#hubLockerExceptions")).toContainText("No hold matched");
  await box.locator('[data-officer-locker="RS3"]').click();
  await expect(page.locator("#hubLockerDialog")).toBeVisible();
});

test("Officer map loads by itself when the Locker Desk board paints, without the fixture hook", async ({ page }) => {
  await unlockMemberHub(page, { role: { officer: true, canManageEvents: true } });
  await page.evaluate((fx) => {
    window.__kosMapCalls = [];
    const base = window.__kosSb || {};
    const prevRpc = typeof base.rpc === "function" ? base.rpc.bind(base) : null;
    window.__kosSb = Object.assign({}, base, {
      rpc: async (name, args) => {
        window.__kosMapCalls.push(name);
        if (name === "officer_locker_map") return { data: fx, error: null };
        if (name === "officer_locker_board") {
          return { data: { ok: true, lockers: [], waiting: [], summary: [], urls: {} }, error: null };
        }
        if (name === "is_krewe_officer") return { data: true, error: null };
        return prevRpc ? prevRpc(name, args) : { data: null, error: null };
      }
    });
  }, officerFixture());
  await page.locator('[data-hub-tab="officer"]').click();
  await page.locator('#deskOff-gear [data-tool="tool:hubLockers"]').click();
  // Normal use: the desk loads its board through its own private loader.
  await expect.poll(() => page.evaluate(() => window.__kosMapCalls.filter((n) => n === "officer_locker_map").length)).toBeGreaterThan(0);
  const box = page.locator("#hubLockerMapBox");
  await expect(box.locator(".lm-cell")).toHaveCount(29);
  await expect(box.locator("#hubLockerHolds")).toContainText("RL5");
  await expect(page.locator("#hubLockerExceptions")).toContainText("Mock Payer U");
});
