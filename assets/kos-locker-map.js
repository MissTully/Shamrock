/* Locker map: members pick a locker, hold it 20 minutes, and pay on Zeffy.
   Officers see the same map with holds, pending deadlines, and payment exceptions.
   Data comes from sql/kos_locker_map.sql. Names are never shown on the member map. */
(function () {
  var SMALL_URL = "https://www.zeffy.com/en-US/ticketing/krewe-locker-rental-small";
  var LARGE_URL = "https://www.zeffy.com/en-US/ticketing/krewe-locker-rental-large";

  var memberMap = null;
  var officerMap = null;
  var switchFrom = null; // locker row the member wants to give up
  var tickTimer = null;
  var bound = false;
  var fixtureMode = false;

  function sb() {
    if (window.__kosSb) return window.__kosSb;
    if (window.kosSupabase) return window.kosSupabase;
    if (window.supabaseClient) return window.supabaseClient;
    return null;
  }

  function esc(v) {
    return (v == null ? "" : String(v)).replace(/[&<>"']/g, function (c) {
      return { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c];
    });
  }

  function price(size) { return size === "large" ? "$200" : "$75"; }
  function sizeWord(size) { return size === "large" ? "large" : "small"; }

  function payUrl(size) {
    var links = document.getElementById(size === "large" ? "lockerPayLarge" : "lockerPaySmall");
    var href = links && links.getAttribute("href");
    if (href && href.indexOf("https://www.zeffy.com/") === 0) return href;
    return size === "large" ? LARGE_URL : SMALL_URL;
  }

  function msg(id, text, kind) {
    var el = document.getElementById(id);
    if (!el) return;
    el.textContent = text || "";
    el.className = "msg" + (kind ? " " + kind : "");
  }

  function fmtDate(iso) {
    if (!iso) return "";
    try {
      return new Date(iso).toLocaleString("en-US", { timeZone: "America/New_York", month: "short", day: "numeric", hour: "numeric", minute: "2-digit" }) + " ET";
    } catch (e) { return String(iso); }
  }

  function mmss(ms) {
    var s = Math.max(0, Math.floor(ms / 1000));
    var m = Math.floor(s / 60);
    s = s % 60;
    return m + ":" + (s < 10 ? "0" : "") + s;
  }

  // Lay out one bank. The right bank uses 10 equal grid rows so every RS locker
  // (small) spans 2 rows and every RL locker (large) spans 5 rows. Five RS
  // lockers stacked then match two RL lockers stacked, and all RS lockers are
  // the same size. Positions follow the physical banks by locker number.
  var RIGHT_SMALL_COLUMNS = {
    RS1: [4, 1], RS4: [4, 2], RS7: [4, 3], RS10: [4, 4], RS13: [4, 5],
    RS2: [5, 1], RS5: [5, 2], RS8: [5, 3], RS11: [5, 4], RS14: [5, 5],
    RS3: [7, 1], RS6: [7, 2], RS9: [7, 3], RS12: [7, 4], RS15: [7, 5]
  };

  // Right bank tracks follow the photo: RL columns 1, 2, 3 and 6 are wider than the RS columns 4, 5 and 7.
  var RIGHT_TRACKS = "minmax(0,1.7fr) minmax(0,1.7fr) minmax(0,1.7fr) minmax(0,1fr) minmax(0,1fr) minmax(0,1.7fr) minmax(0,1fr)";

  function bankHtml(rows, bank, officer) {
    var list = (rows || []).filter(function (r) { return r.bank === bank; });
    if (!list.length) return "";
    var cols = 1;
    var gridRows = 1;
    list.forEach(function (r) {
      cols = Math.max(cols, (r.grid_col || 1) + (r.col_span || 1) - 1);
      gridRows = Math.max(gridRows, (r.grid_row || 1) + (r.row_span || 1) - 1);
    });
    if (bank === "right") gridRows = 10;
    var html = '<div class="lm-bank lm-bank-' + bank + '" style="grid-template-columns:' + (bank === "right" && cols === 7 ? RIGHT_TRACKS : "repeat(" + cols + ", minmax(0,1fr))") + ';grid-template-rows:repeat(' + gridRows + ', var(--lm-unit, 30px))">';
    list.forEach(function (r) {
      html += officer ? officerCell(r) : memberCell(r);
    });
    html += "</div>";
    return html;
  }

  function place(r) {
    var n = String(r.locker_number || "").toUpperCase();
    var m = /^(LL|RL|RS)(\d+)$/.exec(n);
    if (m && m[1] === "LL") {
      var k = parseInt(m[2], 10);
      if (k >= 1 && k <= 6) return "grid-column:" + (((k - 1) % 3) + 1) + ";grid-row:" + (k <= 3 ? 1 : 2) + ";";
    }
    if (m && m[1] === "RL") {
      var j = parseInt(m[2], 10);
      if (j >= 1 && j <= 8) {
        var col = j <= 6 ? ((j - 1) % 3) + 1 : 6;
        var top = j <= 3 || j === 7;
        return "grid-column:" + col + ";grid-row:" + (top ? "1 / span 5" : "6 / span 5") + ";";
      }
    }
    if (RIGHT_SMALL_COLUMNS[n]) {
      var c = RIGHT_SMALL_COLUMNS[n];
      return "grid-column:" + c[0] + ";grid-row:" + ((c[1] - 1) * 2 + 1) + " / span 2;";
    }
    // Unknown number: fall back to the stored layout.
    return "grid-column:" + (r.grid_col || 1) + " / span " + (r.col_span || 1) + ";grid-row:" + (r.grid_row || 1) + " / span " + (r.row_span || 1) + ";";
  }

  var STATE_TEXT = {
    open: "open",
    taken: "taken",
    held: "on hold",
    my_hold: "your hold",
    mine: "yours",
    pending_mine: "yours, payment due",
    comp: "not available"
  };

  function memberCell(r) {
    var state = r.state || "taken";
    var clickable = state === "open" || state === "mine" || state === "pending_mine";
    if (switchFrom) {
      clickable = state === "open" && r.size === switchFrom.size;
    }
    var label = r.locker_number + ", " + sizeWord(r.size) + ", " + (STATE_TEXT[state] || state);
    var tag = clickable ? "button" : "div";
    var attrs = clickable
      ? ' type="button" data-map-locker="' + esc(r.id) + '"'
      : ' role="img" aria-disabled="true"';
    var extra = state === "mine" && !switchFrom ? '<small>Renew</small>' : "";
    if (state === "pending_mine") extra = "<small>Pay</small>";
    return "<" + tag + ' class="lm-cell lm-' + esc(state) + (r.size === "large" ? " lm-large" : " lm-small") + '" style="' + place(r) + '"' + attrs +
      ' aria-label="' + esc(label) + '" title="' + esc(label) + '"><b>' + esc(r.locker_number) + "</b>" + extra + "</" + tag + ">";
  }

  function officerCell(r) {
    var status = r.status || "available";
    var cls = status === "available" ? "open" : status === "assigned" ? "paid" : status === "pending_payment" ? "pending" : status;
    if (r.hold) cls = "held";
    var who = status === "available" ? "Open" : (r.holder_name || "");
    var flags = "";
    if (r.pending_overdue) flags += '<small class="lm-flag">Past deadline</small>';
    else if (status === "pending_payment" && r.pending_until) flags += "<small>Due " + esc(fmtDate(r.pending_until).replace(/,.*/, "")) + "</small>";
    if (r.hold) flags += '<small>Hold ' + esc(mmss(new Date(r.hold.expires_at) - new Date())) + "</small>";
    var label = r.locker_number + ", " + who + (r.hold ? ", on hold" : "") + (r.pending_overdue ? ", pending payment past deadline" : "");
    return '<button type="button" class="lm-cell lm-off lm-off-' + esc(cls) + (r.pending_overdue ? " lm-overdue" : "") + '" style="' + place(r) +
      '" data-officer-locker="' + esc(r.locker_number) + '" aria-label="' + esc(label) + '" title="' + esc(label) + '"><b>' + esc(r.locker_number) +
      '</b><span class="lm-who">' + esc(who) + "</span>" + flags + "</button>";
  }

  function renderMember() {
    var host = document.getElementById("lockerMap");
    if (!host) return;
    if (!memberMap || !memberMap.ok) {
      host.innerHTML = '<p class="empty">' + esc((memberMap && memberMap.message) || "Sign in to see the locker map.") + "</p>";
      return;
    }
    var rows = memberMap.lockers || [];
    if (!rows.length || !rows[0].bank) {
      host.innerHTML = '<p class="empty">The locker map is not ready yet.</p>';
      return;
    }
    host.innerHTML =
      '<div class="lm-banks">' +
      '<figure class="lm-figure"><figcaption>Left bank</figcaption>' + bankHtml(rows, "left", false) + "</figure>" +
      '<figure class="lm-figure lm-figure-right"><figcaption>Right bank</figcaption><div class="lm-scroll">' + bankHtml(rows, "right", false) + "</div></figure>" +
      "</div>";
    renderHolds();
    renderCredits();
    renderSwitchNote();
  }

  function renderSwitchNote() {
    var pick = document.getElementById("lockerMapPick");
    if (!pick) return;
    if (!switchFrom) { if (pick.getAttribute("data-mode") === "switch") { pick.hidden = true; pick.innerHTML = ""; pick.removeAttribute("data-mode"); } return; }
    pick.setAttribute("data-mode", "switch");
    pick.hidden = false;
    pick.innerHTML = "<p>Switching from <b>" + esc(switchFrom.locker_number) + "</b>. Tap an open " + sizeWord(switchFrom.size) +
      ' locker, or <button type="button" class="btn" data-map-cancel-switch>cancel</button>.</p>';
  }

  function renderCredits() {
    var el = document.getElementById("lockerCreditNote");
    if (!el || !memberMap) return;
    var c = memberMap.credits || {};
    var bits = [];
    if (c.small > 0) bits.push(c.small + " small");
    if (c.large > 0) bits.push(c.large + " large");
    el.textContent = bits.length
      ? "You have a paid locker payment with no locker yet (" + bits.join(" and ") + "). Pick an open locker of that size and it is yours with no new payment."
      : "";
  }

  function myHolds() {
    return (memberMap && memberMap.holds) || [];
  }

  function renderHolds() {
    var bar = document.getElementById("lockerHoldBar");
    if (!bar) return;
    var holds = myHolds();
    if (!holds.length) {
      bar.hidden = true;
      bar.innerHTML = "";
      stopTick();
      return;
    }
    bar.hidden = false;
    bar.innerHTML = holds.map(function (h) {
      var what = h.kind === "renewal" ? "Renewal of " : h.kind === "switch" ? "Switch to " : h.kind === "pending" ? "Payment for " : "Hold on ";
      var from = h.kind === "switch" && h.from_locker_number ? " (from " + esc(h.from_locker_number) + ")" : "";
      return '<div class="locker-hold" data-hold="' + esc(h.id) + '"><div><b>' + what + esc(h.locker_number) + "</b>" + from +
        ' · ' + sizeWord(h.size) + " " + price(h.size) +
        '<span class="locker-hold-timer">Time left <b data-hold-timer="' + esc(h.expires_at) + '">' + esc(mmss(new Date(h.expires_at) - Date.now())) + "</b></span></div>" +
        '<div class="locker-hold-actions"><a class="btn btn-green locker-pay" target="_blank" rel="noopener noreferrer" href="' + esc(payUrl(h.size)) + '">Pay ' + price(h.size) + ' on Zeffy</a> ' +
        '<button type="button" class="btn" data-release-hold="' + esc(h.id) + '">Release</button></div></div>';
    }).join("");
    startTick();
  }

  function startTick() {
    if (tickTimer) return;
    tickTimer = setInterval(function () {
      var els = document.querySelectorAll("[data-hold-timer]");
      var expired = false;
      Array.prototype.forEach.call(els, function (el) {
        var left = new Date(el.getAttribute("data-hold-timer")) - Date.now();
        el.textContent = mmss(left);
        if (left <= 0) expired = true;
      });
      if (expired) {
        stopTick();
        loadMemberMap().then(function () {
          msg("lockerMapMsg", "A hold ran out. If you already paid, give it a minute. Otherwise pick the locker again.", "");
        });
      }
      if (!els.length) stopTick();
    }, 1000);
  }

  function stopTick() {
    if (tickTimer) { clearInterval(tickTimer); tickTimer = null; }
  }

  async function loadMemberMap() {
    var host = document.getElementById("lockerMap");
    if (!host) return;
    if (fixtureMode) {
      if (window.__kosMap) { memberMap = window.__kosMap; renderMember(); }
      return;
    }
    var client = sb();
    if (!client || !client.rpc) {
      memberMap = { ok: false, message: "Sign in to see the locker map." };
      renderMember();
      return;
    }
    try {
      var res = await client.rpc("member_locker_map");
      if (fixtureMode) return;
      if (res && res.error) memberMap = { ok: false, message: "The locker map is not available yet." };
      else memberMap = res && res.data ? res.data : { ok: false };
    } catch (e) {
      memberMap = { ok: false, message: "Could not load the locker map." };
    }
    renderMember();
  }

  function findLocker(id) {
    var rows = (memberMap && memberMap.lockers) || [];
    for (var i = 0; i < rows.length; i++) if (String(rows[i].id) === String(id)) return rows[i];
    return null;
  }

  function showPick(row) {
    var pick = document.getElementById("lockerMapPick");
    if (!pick) return;
    var mine = row.state === "mine";
    var pending = row.state === "pending_mine";
    pick.hidden = false;
    var text;
    var actions = "";
    if (switchFrom) {
      text = "Switch from <b>" + esc(switchFrom.locker_number) + "</b> to <b>" + esc(row.locker_number) + "</b> (" + sizeWord(row.size) + ", " + price(row.size) + ")?";
      actions = '<button type="button" class="btn btn-green" data-map-hold="' + esc(row.id) + '" data-renew-from="' + esc(switchFrom.id) + '">Hold ' + esc(row.locker_number) + ' and pay</button> ';
    } else if (mine) {
      text = "<b>" + esc(row.locker_number) + "</b> is your locker. Renew it to keep it next season, or switch to another open " + sizeWord(row.size) + " locker.";
      actions = '<button type="button" class="btn btn-green" data-map-hold="' + esc(row.id) + '">Renew ' + esc(row.locker_number) + "</button> " +
        '<button type="button" class="btn" data-map-switch="' + esc(row.id) + '">Switch to another locker</button> ';
    } else if (pending) {
      text = "<b>" + esc(row.locker_number) + "</b> is held for you until " + esc(fmtDate(row.pending_until)) + ". Put it on hold and pay " + price(row.size) + " to keep it.";
      actions = '<button type="button" class="btn btn-green" data-map-hold="' + esc(row.id) + '">Hold ' + esc(row.locker_number) + " and pay</button> ";
    } else {
      text = "Hold <b>" + esc(row.locker_number) + "</b> (" + sizeWord(row.size) + ", " + price(row.size) + ") for 20 minutes while you pay?";
      actions = '<button type="button" class="btn btn-green" data-map-hold="' + esc(row.id) + '">Hold ' + esc(row.locker_number) + "</button> ";
    }
    pick.innerHTML = "<p>" + text + "</p><div class=\"locker-hold-actions\">" + actions +
      '<button type="button" class="btn" data-map-cancel-switch>Cancel</button></div>';
  }

  async function holdLocker(id, renewFrom, button) {
    var client = sb();
    if (!client || !client.rpc) { msg("lockerMapMsg", "Sign in to pick a locker.", "error"); return; }
    if (button) button.disabled = true;
    var res;
    try {
      res = await client.rpc("member_hold_locker", { p_locker_id: id, p_renew_from: renewFrom || null });
    } catch (e) {
      res = { error: e };
    }
    if (button) button.disabled = false;
    var data = res && res.data;
    if (!res || res.error || !data || data.ok === false) {
      msg("lockerMapMsg", (data && data.message) || (res && res.error && res.error.message) || "Could not hold that locker.", "error");
      await loadMemberMap();
      return;
    }
    switchFrom = null;
    if (fixtureMode && data.credit && memberMap) {
      var row = findLocker(id);
      var c = memberMap.credits || { small: 0, large: 0 };
      if (row && c[sizeWord(row.size)] > 0) c[sizeWord(row.size)] -= 1;
      memberMap.credits = c;
      if (row) { row.state = "mine"; row.mine = true; }
      renderMember();
    }
    var pick = document.getElementById("lockerMapPick");
    if (pick) { pick.hidden = true; pick.innerHTML = ""; }
    msg("lockerMapMsg", data.message || "", "success");
    await loadMemberMap();
    if (typeof window.kosLoadLockers === "function") { try { await window.kosLoadLockers(); } catch (e2) {} }
  }

  async function releaseHold(id) {
    var client = sb();
    if (!client || !client.rpc) return;
    var res;
    try { res = await client.rpc("member_release_locker_hold", { p_hold_id: id }); } catch (e) { res = { error: e }; }
    var data = res && res.data;
    if (!res || res.error || !data || data.ok === false) {
      msg("lockerMapMsg", (data && data.message) || "Could not release that hold.", "error");
    } else {
      msg("lockerMapMsg", data.message || "Released.", "success");
    }
    await loadMemberMap();
  }

  function bindMember() {
    var wrap = document.getElementById("lockerMapWrap");
    if (!wrap || bound) return;
    bound = true;
    wrap.addEventListener("click", function (ev) {
      var t = ev.target;
      if (!t || !t.closest) return;
      var cell = t.closest("[data-map-locker]");
      if (cell) {
        var row = findLocker(cell.getAttribute("data-map-locker"));
        if (row) showPick(row);
        return;
      }
      var hold = t.closest("[data-map-hold]");
      if (hold) {
        holdLocker(hold.getAttribute("data-map-hold"), hold.getAttribute("data-renew-from"), hold);
        return;
      }
      var sw = t.closest("[data-map-switch]");
      if (sw) {
        switchFrom = findLocker(sw.getAttribute("data-map-switch"));
        var pick = document.getElementById("lockerMapPick");
        if (pick) { pick.hidden = true; }
        renderMember();
        return;
      }
      if (t.closest("[data-map-cancel-switch]")) {
        switchFrom = null;
        var p = document.getElementById("lockerMapPick");
        if (p) { p.hidden = true; p.innerHTML = ""; }
        renderMember();
        return;
      }
      var rel = t.closest("[data-release-hold]");
      if (rel) releaseHold(rel.getAttribute("data-release-hold"));
    });
  }

  // ---------- Officer map ----------
  function ensureOfficerMap() {
    var card = document.getElementById("hubLockers");
    if (!card) return null;
    var box = document.getElementById("hubLockerMapBox");
    if (box) return box;
    box = document.createElement("div");
    box.id = "hubLockerMapBox";
    box.className = "locker-officer-map";
    box.innerHTML =
      '<h3 class="locker-subhead">Locker map</h3>' +
      '<div class="locker-map-legend" aria-hidden="true">' +
      '<span><i class="lm-swatch lm-off-open"></i>Open</span>' +
      '<span><i class="lm-swatch lm-off-paid"></i>Paid</span>' +
      '<span><i class="lm-swatch lm-off-pending"></i>Pending payment</span>' +
      '<span><i class="lm-swatch lm-off-comp"></i>Comp</span>' +
      '<span><i class="lm-swatch lm-off-held"></i>On hold</span>' +
      '<span><i class="lm-swatch lm-overdue-key"></i>Past deadline</span></div>' +
      '<div id="hubLockerMap" class="locker-map"><p class="empty">Loading the locker map...</p></div>' +
      '<div id="hubLockerHolds"></div>' +
      '<h3 class="locker-subhead">Payment exceptions</h3>' +
      '<p class="hub-ei-note">Locker payments that did not match a hold. Link the payment from the locker window, or mark it resolved.</p>' +
      '<div class="rpt-tablewrap"><table class="rpt-table" id="hubLockerExceptionsTable"><thead><tr>' +
      '<th>Paid</th><th>Payer</th><th>Size</th><th>Amount</th><th>Reason</th><th></th>' +
      '</tr></thead><tbody id="hubLockerExceptions"><tr><td colspan="6">Loading...</td></tr></tbody></table></div>';
    var anchor = document.getElementById("hubLockerSearch");
    var filter = anchor && anchor.closest ? anchor.closest(".locker-desk-filter") : null;
    if (filter && filter.parentNode) filter.parentNode.insertBefore(box, filter);
    else card.appendChild(box);
    box.addEventListener("click", onOfficerMapClick);
    return box;
  }

  var REASONS = {
    no_matching_hold: "No hold matched",
    hold_expired_or_released: "Hold ran out or was released",
    unlinked_payment: "Paid, no locker linked"
  };

  function renderOfficer() {
    var box = ensureOfficerMap();
    if (!box) return;
    var host = document.getElementById("hubLockerMap");
    if (!officerMap || !officerMap.ok) {
      if (host) host.innerHTML = '<p class="empty">' + esc((officerMap && officerMap.message) || "The officer map is not available yet.") + "</p>";
      return;
    }
    var rows = officerMap.lockers || [];
    host.innerHTML = '<div class="lm-banks">' +
      '<figure class="lm-figure"><figcaption>Left bank</figcaption>' + bankHtml(rows, "left", true) + "</figure>" +
      '<figure class="lm-figure lm-figure-right"><figcaption>Right bank</figcaption><div class="lm-scroll">' + bankHtml(rows, "right", true) + "</div></figure></div>";
    var holds = officerMap.holds || [];
    var hh = document.getElementById("hubLockerHolds");
    hh.innerHTML = holds.length
      ? '<p class="hub-ei-note">Active holds: ' + holds.map(function (h) {
          return esc(h.locker_number) + " (" + esc(h.holder_name || "Member") + ", " + esc(mmss(new Date(h.expires_at) - Date.now())) +
            ' left) <button type="button" class="btn" data-officer-release-hold="' + esc(h.id) + '">Release hold</button>';
        }).join(" · ") + "</p>"
      : "";
    var ex = officerMap.exceptions || [];
    var body = document.getElementById("hubLockerExceptions");
    body.innerHTML = ex.length ? ex.map(function (e) {
      return "<tr><td>" + esc(fmtDate(e.paid_at)) + "</td><td>" + esc(e.member_name || e.payer_name || e.payer_email || "") + "</td><td>" +
        esc(e.size || "") + "</td><td>" + esc(e.amount_cents != null ? (e.amount_cents / 100).toFixed(2) : "") + "</td><td>" +
        esc(REASONS[e.reason] || e.reason || "") + '</td><td><button type="button" class="btn" data-resolve-exception="' + esc(e.payment_id) + '">Mark resolved</button></td></tr>';
    }).join("") : '<tr><td colspan="6">No payment exceptions.</td></tr>';
  }

  async function onOfficerMapClick(ev) {
    var t = ev.target;
    if (!t || !t.closest) return;
    var cell = t.closest("[data-officer-locker]");
    if (cell) {
      if (typeof window.kosOpenLocker === "function") window.kosOpenLocker(cell.getAttribute("data-officer-locker"));
      return;
    }
    var client = sb();
    var rel = t.closest("[data-officer-release-hold]");
    if (rel && client) {
      var r = await client.rpc("officer_locker_release_hold", { p_hold_id: rel.getAttribute("data-officer-release-hold") });
      if (r && r.data && r.data.ok === false) window.alert(r.data.message);
      await loadOfficerMap();
      return;
    }
    var res = t.closest("[data-resolve-exception]");
    if (res && client) {
      await client.rpc("officer_locker_resolve_exception", { p_payment_id: res.getAttribute("data-resolve-exception"), p_note: null });
      await loadOfficerMap();
    }
  }

  async function loadOfficerMap() {
    if (!document.getElementById("hubLockers") || fixtureMode) return;
    var client = sb();
    if (!client || !client.rpc) return;
    ensureOfficerMap();
    try {
      var res = await client.rpc("officer_locker_map");
      if (fixtureMode) return;
      officerMap = res && !res.error && res.data ? res.data : { ok: false };
    } catch (e) {
      if (fixtureMode) return;
      officerMap = { ok: false };
    }
    renderOfficer();
  }

  // Fixture hook for previews and tests. Never touches the live database.
  window.kosPaintLockerMapFixture = function (member, officer) {
    fixtureMode = true;
    if (member) { memberMap = member; bindMember(); renderMember(); }
    if (officer) { officerMap = officer; renderOfficer(); }
  };
  window.kosLoadLockerMap = loadMemberMap;
  window.kosLoadOfficerLockerMap = loadOfficerMap;

  function wrapLoader(name, after) {
    var prev = window[name];
    if (typeof prev !== "function" || prev.__lockerMap) return;
    var wrapped = function () {
      var out = prev.apply(this, arguments);
      Promise.resolve(out).then(after, after);
      return out;
    };
    wrapped.__lockerMap = true;
    window[name] = wrapped;
  }

  function hook() {
    wrapLoader("kosLoadLockers", function () { bindMember(); loadMemberMap(); });
    wrapLoader("kosLoadOfficerLockers", loadOfficerMap);
    wrapLoader("kosPaintLockerOfficer", function () { setTimeout(loadOfficerMap, 0); });
  }

  // The desk loads the officer board through its own private loader, so listen
  // for the board paint instead of wrapping the window functions only.
  var officerPaintHooked = false;
  function hookOfficerPaint() {
    if (officerPaintHooked) return;
    officerPaintHooked = true;
    window.addEventListener("kos-locker-officer-painted", function () {
      if (!fixtureMode) loadOfficerMap();
    });
  }

  function start() {
    hook();
    hookOfficerPaint();
    bindMember();
    setTimeout(function () {
      hook();
      bindMember();
      if (document.getElementById("lockerMap")) loadMemberMap();
      if (document.getElementById("hubLockers") && !fixtureMode) loadOfficerMap();
    }, 700);
  }

  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", start);
  else start();
})();
