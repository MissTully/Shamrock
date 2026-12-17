/* Van pools: seats on a krewe van. A paid van sells seats through its own Zeffy
   campaign. A free van ($0) lets members reserve right here in the Hub.
   Everything lives in the Parade tab's Van Pools card (#vanCard): members see
   open vans (#vanList); officers also get the controls to post, edit, open,
   close, and delete vans, confirm drivers, and read the manifest (#vanOfficerDesk).
   Seat counts come from SECURITY DEFINER RPCs, so rider names stay on the officer desk.
   Local fixtures: window.__kosHubSetVanpools and window.__kosHubSetOfficerVanpools. */
(function (global) {
  "use strict";

  var memberModel = null;
  var officerModel = null;
  var memberMsg = {};
  var officerMsg = "";
  var officerMsgKind = "";
  var editingId = "";
  var formDraft = null;

  function esc(s) {
    return String(s == null ? "" : s).replace(/[&<>"']/g, function (c) {
      return ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c];
    });
  }

  function client() {
    return global.__kosSb || null;
  }

  function injectCss() {
    if (document.getElementById("kosVanpoolsCss")) return;
    var s = document.createElement("style");
    s.id = "kosVanpoolsCss";
    s.textContent = [
      ".vp-card{border:1px solid var(--line,#d9e3d6);border-radius:14px;padding:14px;margin:0 0 12px;background:#fff;}",
      ".vp-title{font-family:var(--display);color:var(--green-800);font-size:19px;font-weight:700;margin:0 0 4px;}",
      ".vp-line{font-size:15.5px;margin:2px 0;line-height:1.45;}",
      ".vp-seats{font-weight:700;color:var(--green-800);margin:8px 0;}",
      ".vp-soldout{font-weight:700;color:#9b2c2c;margin:8px 0;}",
      ".vp-mine{background:#eef7ec;border-radius:10px;padding:8px 10px;margin:8px 0;font-weight:600;}",
      ".vp-actions{display:flex;flex-wrap:wrap;gap:8px;align-items:center;margin:8px 0 4px;}",
      ".vp-actions .btn{min-height:44px;}",
      ".vp-bonus{font-size:14px;color:var(--muted);}",
      ".vp-help{font-size:14px;color:var(--muted);margin:6px 0 0;}",
      ".vp-badge{display:inline-block;font-size:13px;font-weight:700;border-radius:999px;padding:2px 10px;margin-left:6px;vertical-align:middle;}",
      ".vp-badge.draft{background:#f1f1f1;color:#555;}",
      ".vp-badge.open{background:#e3f4df;color:#1f5e2a;}",
      ".vp-badge.closed{background:#fbe9e7;color:#8a2b1d;}",
      ".vp-form label{display:block;font-weight:600;margin:0 0 4px;}",
      ".vp-form input,.vp-form select,.vp-form textarea{width:100%;box-sizing:border-box;font-size:17px;min-height:44px;margin:0 0 10px;}",
      ".vp-form textarea{min-height:80px;}",
      ".vp-grid{display:grid;grid-template-columns:1fr 1fr;gap:0 12px;}",
      "@media (max-width:640px){.vp-grid{grid-template-columns:1fr;}}",
      ".vp-table{width:100%;border-collapse:collapse;font-size:14.5px;margin:6px 0 10px;}",
      ".vp-table th,.vp-table td{border-bottom:1px solid #e6ece4;padding:6px 6px;text-align:left;vertical-align:top;}",
      ".vp-tablewrap{max-width:100%;overflow-x:auto;}",
      ".vp-msg{margin:0 0 10px;font-weight:600;}",
      ".vp-msg.error{color:#9b2c2c;}",
      ".vp-msg.success{color:#1f5e2a;}",
      "#vanOfficerDesk{max-width:100%;border-top:2px dashed var(--line,#d9e3d6);margin-top:18px;padding-top:14px;}",
      ".vp-officer-head{font-family:var(--display);color:var(--green-800);margin:0 0 4px;font-size:20px;}",
      ".vp-seat-pick{display:flex;gap:8px;align-items:center;flex-wrap:wrap;}",
      ".vp-seat-pick select{font-size:17px;min-height:44px;}"
    ].join("");
    document.head.appendChild(s);
  }

  /* ---------- time and money ---------- */
  function etParts(value) {
    var d = new Date(value);
    if (isNaN(d.getTime())) return null;
    var fmt = new Intl.DateTimeFormat("en-US", {
      timeZone: "America/New_York", year: "numeric", month: "2-digit", day: "2-digit",
      hour: "2-digit", minute: "2-digit", hourCycle: "h23"
    });
    var map = {};
    fmt.formatToParts(d).forEach(function (p) { map[p.type] = p.value; });
    return map;
  }

  function whenEt(value) {
    var d = new Date(value);
    if (!value || isNaN(d.getTime())) return "";
    var date = d.toLocaleDateString("en-US", { weekday: "short", month: "short", day: "numeric", year: "numeric", timeZone: "America/New_York" });
    var time = d.toLocaleTimeString("en-US", { hour: "numeric", minute: "2-digit", timeZone: "America/New_York" });
    return date + ", " + time + " ET";
  }

  function toEtInput(iso) {
    var p = etParts(iso);
    if (!p) return "";
    return p.year + "-" + p.month + "-" + p.day + "T" + p.hour + ":" + p.minute;
  }

  function fromEtInput(value) {
    var m = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})/.exec(value || "");
    if (!m) return null;
    var y = +m[1], mo = +m[2], d = +m[3], h = +m[4], mi = +m[5];
    var want = Date.UTC(y, mo - 1, d, h, mi);
    var utc = want;
    for (var i = 0; i < 4; i++) {
      var parts = etParts(new Date(utc));
      if (!parts) break;
      var asUtc = Date.UTC(+parts.year, +parts.month - 1, +parts.day, +parts.hour, +parts.minute);
      if (asUtc === want) break;
      utc += (want - asUtc);
    }
    return new Date(utc).toISOString();
  }

  function money(cents) {
    var n = Number(cents);
    if (!isFinite(n)) return "";
    return "$" + (n % 100 === 0 ? String(n / 100) : (n / 100).toFixed(2));
  }

  function seatWord(n) {
    return Number(n) === 1 ? "seat" : "seats";
  }

  function safeHttps(url) {
    var u = String(url || "").trim();
    return /^https:\/\//i.test(u) ? u : "";
  }

  /* ---------- member card ---------- */
  function memberVanHtml(v) {
    var left = Math.max(0, Number(v.seats_left) || 0);
    var cap = Number(v.capacity) || 0;
    var open = v.status === "open";
    var link = open ? safeHttps(v.payment_url) : "";
    var html = '<div class="vp-card" data-van-id="' + esc(v.id) + '">';
    html += '<div class="vp-title">' + esc(v.van_name) + "</div>";
    if (v.event_name) html += '<div class="vp-line">For: ' + esc(v.event_name) + "</div>";
    if (v.departure_at) html += '<div class="vp-line"><b>Leaves:</b> ' + esc(whenEt(v.departure_at)) + "</div>";
    if (v.pickup_location) html += '<div class="vp-line"><b>Pickup:</b> ' + esc(v.pickup_location) + "</div>";
    var free = Number(v.price_cents) === 0;
    if (free) html += '<div class="vp-line"><b>Price:</b> Free</div>';
    else if (v.price_cents != null) html += '<div class="vp-line"><b>Price:</b> ' + esc(money(v.price_cents)) + " per seat</div>";
    if (v.notes) html += '<div class="vp-line">' + esc(v.notes) + "</div>";

    if (open && left > 0) {
      html += '<div class="vp-seats">' + left + " of " + cap + " " + seatWord(cap) + " left</div>";
    } else if (open) {
      html += '<div class="vp-soldout">Sold out</div>';
    } else {
      html += '<div class="vp-soldout">Seat sales are closed</div>';
    }

    var paid = Number(v.my_paid_seats) || 0;
    var held = Number(v.my_reserved_seats) || 0;
    if (paid > 0) {
      html += '<div class="vp-mine">You have ' + paid + " paid " + seatWord(paid) + " on this van.</div>";
    }
    if (held > 0) {
      html += '<div class="vp-mine">You have ' + held + " reserved " + seatWord(held) + " on this van.</div>";
      if (free) {
        html += '<div class="vp-actions"><button type="button" class="btn vp-cancel-seat" data-van="' + esc(v.id) + '">Cancel my ' + seatWord(held) + "</button></div>";
      }
    }

    if (open && free && left > 0) {
      var maxPick = Math.min(8, left + held);
      var opts = "";
      for (var n = 1; n <= maxPick; n++) opts += '<option value="' + n + '"' + (n === (held || 1) ? " selected" : "") + ">" + n + "</option>";
      html += '<div class="vp-actions vp-seat-pick"><label for="vpSeats-' + esc(v.id) + '">Seats</label>' +
        '<select id="vpSeats-' + esc(v.id) + '" class="vp-seat-count">' + opts + "</select>" +
        '<button type="button" class="btn btn-green vp-reserve" data-van="' + esc(v.id) + '">' + (held ? "Change my seats" : "Reserve a free seat") + "</button></div>";
      html += '<p class="vp-help">Free van. Your seat is confirmed as soon as you reserve.</p>';
    } else if (open && free && held > 0 && left === 0) {
      html += '<p class="vp-help">The van is full. Your reserved seats are safe.</p>';
    }

    if (open && !free && left > 0 && link) {
      html += '<div class="vp-actions"><a class="btn btn-green vp-buy" href="' + esc(link) +
        '" target="_blank" rel="noopener">Buy a seat on Zeffy</a></div>';
      html += '<p class="vp-help">Buy one ticket for each seat. Use the email on your krewe profile so your seat shows up here after Zeffy confirms the payment.</p>';
    }

    html += '<div class="vp-line" style="margin-top:10px;">';
    if (v.i_am_driver) {
      html += "<b>Driver:</b> You are driving this van. Thank you!";
    } else if (!v.driver_needed && v.driver_display) {
      html += "<b>Driver:</b> " + esc(v.driver_display);
    } else {
      html += "<b>Driver needed</b>";
    }
    html += "</div>";
    if (v.driver_needed && !v.i_am_driver) {
      if (v.my_driver_offer === "offered") {
        html += '<div class="vp-actions"><span>You offered to drive. An officer will confirm.</span>' +
          '<button type="button" class="btn vp-withdraw" data-van="' + esc(v.id) + '">Withdraw offer</button></div>';
      } else {
        html += '<div class="vp-actions"><button type="button" class="btn btn-green vp-volunteer" data-van="' + esc(v.id) + '">Volunteer to drive</button>' +
          (v.priority_driver !== false ? '<span class="vp-bonus">+60 Clovers priority shift</span>' : "") + "</div>";
      }
    }
    var msg = memberMsg[v.id];
    if (msg) html += '<div class="vp-msg ' + esc(msg.kind || "") + '" role="status">' + esc(msg.text) + "</div>";
    html += "</div>";
    return html;
  }

  function renderMember(model) {
    var wrap = document.getElementById("vanList");
    if (!wrap) return;
    injectCss();
    memberModel = model || { vans: [] };
    var vans = Array.isArray(memberModel.vans) ? memberModel.vans : [];
    var note = memberModel.mockNote ? '<p class="vp-msg" data-mock-note>' + esc(memberModel.mockNote) + "</p>" : "";
    if (memberModel.message && !vans.length) {
      wrap.innerHTML = note + '<p class="empty">' + esc(memberModel.message) + "</p>";
      return;
    }
    if (!vans.length) {
      wrap.innerHTML = note + '<p class="empty">No van pools posted yet.</p>';
      return;
    }
    wrap.innerHTML = note + vans.map(memberVanHtml).join("");
    wrap.querySelectorAll(".vp-volunteer").forEach(function (b) {
      b.addEventListener("click", function () { volunteer(b.getAttribute("data-van"), b); });
    });
    wrap.querySelectorAll(".vp-withdraw").forEach(function (b) {
      b.addEventListener("click", function () { withdraw(b.getAttribute("data-van"), b); });
    });
    wrap.querySelectorAll(".vp-reserve").forEach(function (b) {
      b.addEventListener("click", function () {
        var id = b.getAttribute("data-van");
        var sel = document.getElementById("vpSeats-" + id);
        reserveSeat(id, sel ? parseInt(sel.value, 10) || 1 : 1, b);
      });
    });
    wrap.querySelectorAll(".vp-cancel-seat").forEach(function (b) {
      b.addEventListener("click", function () { cancelSeat(b.getAttribute("data-van"), b); });
    });
  }

  async function reserveSeat(id, seats, btn) {
    if (!id) return;
    if (btn) btn.disabled = true;
    try {
      if (global.__kosVanpoolsLocked) {
        var v = findMemberVan(id);
        if (v) {
          var held = Number(v.my_reserved_seats) || 0;
          var left = Number(v.seats_left) || 0;
          if (seats - held > left) {
            memberMsg[id] = { kind: "error", text: "This van is full. Only " + left + " " + seatWord(left) + " left." };
          } else {
            v.seats_left = left - (seats - held);
            v.seats_taken = (Number(v.seats_taken) || 0) + (seats - held);
            v.my_reserved_seats = seats;
            memberMsg[id] = { kind: "success", text: "Your " + (seats === 1 ? "seat is" : seats + " seats are") + " reserved. See you at pickup." };
          }
        }
        renderMember(memberModel);
        return;
      }
      var c = client();
      if (!c || typeof c.rpc !== "function") throw new Error("Still connecting. Try again in a moment.");
      var res = await c.rpc("member_reserve_vanpool_seat", { p_vanpool_id: id, p_seats: seats });
      if (res.error) throw res.error;
      var d = res.data || {};
      memberMsg[id] = { kind: d.ok === false ? "error" : "success", text: d.message || "Your seat is reserved." };
      await refreshMember();
    } catch (e) {
      memberMsg[id] = { kind: "error", text: (e && e.message) || "Could not reserve. Try again." };
      renderMember(memberModel);
    }
  }

  async function cancelSeat(id, btn) {
    if (!id) return;
    if (!global.confirm("Cancel your reserved seat on this van? It opens up for another member.")) return;
    if (btn) btn.disabled = true;
    try {
      if (global.__kosVanpoolsLocked) {
        var v = findMemberVan(id);
        if (v) {
          var held = Number(v.my_reserved_seats) || 0;
          v.seats_left = (Number(v.seats_left) || 0) + held;
          v.seats_taken = Math.max(0, (Number(v.seats_taken) || 0) - held);
          v.my_reserved_seats = 0;
        }
        memberMsg[id] = { kind: "success", text: "Your seat was cancelled. It is open for another member." };
        renderMember(memberModel);
        return;
      }
      var c = client();
      if (!c || typeof c.rpc !== "function") throw new Error("Still connecting. Try again in a moment.");
      var res = await c.rpc("member_cancel_vanpool_seat", { p_vanpool_id: id });
      if (res.error) throw res.error;
      var d = res.data || {};
      memberMsg[id] = { kind: d.ok === false ? "error" : "success", text: d.message || "Your seat was cancelled." };
      await refreshMember();
    } catch (e) {
      memberMsg[id] = { kind: "error", text: (e && e.message) || "Could not cancel. Try again." };
      renderMember(memberModel);
    }
  }

  function findMemberVan(id) {
    var vans = (memberModel && memberModel.vans) || [];
    for (var i = 0; i < vans.length; i++) if (String(vans[i].id) === String(id)) return vans[i];
    return null;
  }

  async function volunteer(id, btn) {
    if (!id) return;
    if (btn) btn.disabled = true;
    try {
      if (global.__kosVanpoolsLocked) {
        var v = findMemberVan(id);
        if (v) v.my_driver_offer = "offered";
        memberMsg[id] = { kind: "success", text: "Thanks for offering to drive. An officer will confirm you." };
        renderMember(memberModel);
        return;
      }
      var c = client();
      if (!c || typeof c.rpc !== "function") throw new Error("Still connecting. Try again in a moment.");
      var res = await c.rpc("member_volunteer_vanpool_driver", { p_vanpool_id: id, p_note: null });
      if (res.error) throw res.error;
      var d = res.data || {};
      memberMsg[id] = { kind: d.ok === false ? "error" : "success", text: d.message || "Thanks for offering to drive." };
      await refreshMember();
    } catch (e) {
      memberMsg[id] = { kind: "error", text: (e && e.message) || "Could not send your offer. Try again." };
      renderMember(memberModel);
    }
  }

  async function withdraw(id, btn) {
    if (!id) return;
    if (btn) btn.disabled = true;
    try {
      if (global.__kosVanpoolsLocked) {
        var v = findMemberVan(id);
        if (v) v.my_driver_offer = "withdrawn";
        memberMsg[id] = { kind: "success", text: "Your offer to drive was withdrawn." };
        renderMember(memberModel);
        return;
      }
      var c = client();
      if (!c || typeof c.rpc !== "function") throw new Error("Still connecting. Try again in a moment.");
      var res = await c.rpc("member_withdraw_vanpool_driver", { p_vanpool_id: id });
      if (res.error) throw res.error;
      var d = res.data || {};
      memberMsg[id] = { kind: d.ok === false ? "error" : "success", text: d.message || "Your offer was withdrawn." };
      await refreshMember();
    } catch (e) {
      memberMsg[id] = { kind: "error", text: (e && e.message) || "Could not withdraw. Try again." };
      renderMember(memberModel);
    }
  }

  async function refreshMember() {
    if (global.__kosVanpoolsLocked) {
      renderMember(global.__kosVanpools || { vans: [] });
      return;
    }
    var c = client();
    if (!c || typeof c.rpc !== "function") {
      renderMember(memberModel || { vans: [] });
      return;
    }
    try {
      var res = await c.rpc("member_vanpools");
      if (global.__kosVanpoolsLocked) {
        renderMember(global.__kosVanpools || { vans: [] });
        return;
      }
      if (res.error) throw res.error;
      var data = res.data || {};
      renderMember({ vans: data.vans || [], message: data.ok === false ? (data.message || "") : "" });
    } catch (e) {
      var wrap = document.getElementById("vanList");
      if (wrap) wrap.innerHTML = '<p class="empty">Could not load van pools.</p>';
    }
  }

  /* ---------- officer desk ---------- */
  function setOfficerMsg(text, kind) {
    officerMsg = text || "";
    officerMsgKind = kind || "";
  }

  function findOfficerVan(id) {
    var vans = (officerModel && officerModel.vans) || [];
    for (var i = 0; i < vans.length; i++) if (String(vans[i].id) === String(id)) return vans[i];
    return null;
  }

  function statusLabel(s) {
    return s === "open" ? "Selling seats" : s === "closed" ? "Closed" : "Draft";
  }

  function formHtml() {
    var m = officerModel || {};
    var v = formDraft || (editingId ? (findOfficerVan(editingId) || {}) : {});
    var events = Array.isArray(m.events) ? m.events : [];
    var members = Array.isArray(m.members) ? m.members : [];
    var evOpts = '<option value="">Pick an event</option>' + events.map(function (e) {
      var sel = String(v.event_id || "") === String(e.id) ? " selected" : "";
      return '<option value="' + esc(e.id) + '"' + sel + ">" + esc(e.name) + (e.start_time ? " (" + esc(whenEt(e.start_time)) + ")" : "") + "</option>";
    }).join("");
    var drOpts = '<option value="">No member driver yet</option>' + members.map(function (p) {
      var sel = String(v.driver_member_id || "") === String(p.id) ? " selected" : "";
      return '<option value="' + esc(p.id) + '"' + sel + ">" + esc(p.name) + "</option>";
    }).join("");
    var cap = v.capacity != null ? v.capacity : 30;
    var price = v.price_cents != null ? (Number(v.price_cents) / 100) : 10;
    return '<form class="vp-form" id="vpForm" autocomplete="off">' +
      "<h3 style=\"margin:0 0 10px;color:var(--green-800);font-family:var(--display);\">" + (editingId ? "Edit van" : "Post a van") + "</h3>" +
      '<label for="vpName">Van name</label><input id="vpName" required maxlength="120" value="' + esc(v.van_name || "") + '" placeholder="Sham Tram" />' +
      '<label for="vpEvent">Event</label><select id="vpEvent">' + evOpts + "</select>" +
      '<div class="vp-grid">' +
        '<div><label for="vpWhen">Departure date and time (ET)</label><input id="vpWhen" type="datetime-local" value="' + esc(v.departure_at ? toEtInput(v.departure_at) : "") + '" /></div>' +
        '<div><label for="vpPickup">Pickup location</label><input id="vpPickup" maxlength="200" value="' + esc(v.pickup_location || "") + '" placeholder="Lot name and street address" /></div>' +
        '<div><label for="vpCap">Capacity (seats)</label><input id="vpCap" type="number" min="1" max="60" value="' + esc(cap) + '" /></div>' +
        '<div><label for="vpPrice">Ticket price per seat ($)</label><input id="vpPrice" type="number" min="0" step="0.01" value="' + esc(price) + '" /></div>' +
      "</div>" +
      '<p class="vp-help" style="margin:-4px 0 10px;">Set $0 for a free van. Members reserve a free seat right in the Hub, with no Zeffy link. You can change capacity at any time, but not below the seats already taken.</p>' +
      '<label for="vpUrl">Zeffy campaign link for this van (paid vans only)</label><input id="vpUrl" type="url" value="' + esc(v.payment_url || "") + '" placeholder="https://www.zeffy.com/en-US/ticketing/..." />' +
      '<p class="vp-help" style="margin:-4px 0 10px;">A paid van needs its own Zeffy campaign before seats go on sale. Do not reuse an event ticket link. Leave this blank for a free van.</p>' +
      '<div class="vp-grid">' +
        '<div><label for="vpDriver">Driver (member)</label><select id="vpDriver">' + drOpts + "</select></div>" +
        '<div><label for="vpDriverName">Or driver name, if not a member</label><input id="vpDriverName" maxlength="120" value="' + esc(v.driver_member_id ? "" : (v.driver_name || "")) + '" /></div>' +
      "</div>" +
      '<label style="display:flex;gap:8px;align-items:center;font-weight:600;"><input id="vpPriority" type="checkbox" style="width:auto;min-height:0;margin:0;"' + (v.priority_driver === false ? "" : " checked") + " /> Member driver earns the 60 Clover priority shift bonus (sent to Approvals)</label>" +
      '<label for="vpNotes" style="margin-top:10px;">Notes for riders</label><textarea id="vpNotes" maxlength="600">' + esc(v.notes || "") + "</textarea>" +
      '<div class="vp-actions"><button class="btn btn-green" type="submit" id="vpSave">' + (editingId ? "Save changes" : "Save as draft") + "</button>" +
      (editingId ? '<button class="btn" type="button" id="vpCancelEdit">Cancel edit</button>' : "") + "</div>" +
      (officerMsg && officerMsgKind === "error" ? '<p class="vp-msg error" role="alert" id="vpFormMsg">' + esc(officerMsg) + "</p>" : "") +
      '<p class="vp-help">New vans start as drafts. Members only see a van after you open seat sales.</p>' +
      "</form>";
  }

  function ridersHtml(v) {
    var riders = (v.riders || []).filter(function (r) { return r.status === "paid" || r.status === "reserved" || r.paid; });
    if (!riders.length) return '<p class="empty">No riders yet.</p>';
    return '<div class="vp-tablewrap"><table class="vp-table vp-manifest"><thead><tr><th>Rider</th><th>Email</th><th>Seats</th><th>Seat</th><th>Paid</th><th>Zeffy reference</th></tr></thead><tbody>' +
      riders.map(function (r) {
        var kind = (r.paid || r.status === "paid") ? "Paid on Zeffy" : "Reserved in the Hub";
        return "<tr><td>" + esc(r.rider_name || "") + "</td><td>" + esc(r.rider_email || "") + "</td><td>" + esc(r.seats) +
          "</td><td>" + kind + "</td><td>" + esc(r.amount_cents != null ? money(r.amount_cents) : "") + "</td><td>" + esc(r.payment_reference || "") + "</td></tr>";
      }).join("") + "</tbody></table></div>";
  }

  function officerVanHtml(v) {
    var taken = Number(v.seats_taken) || 0;
    var cap = Number(v.capacity) || 0;
    var html = '<div class="vp-card" data-officer-van="' + esc(v.id) + '">';
    html += '<div class="vp-title">' + esc(v.van_name) + '<span class="vp-badge ' + esc(v.status || "draft") + '">' + esc(statusLabel(v.status)) + "</span></div>";
    if (v.event_name) html += '<div class="vp-line">For: ' + esc(v.event_name) + "</div>";
    html += '<div class="vp-line"><b>Leaves:</b> ' + (v.departure_at ? esc(whenEt(v.departure_at)) : "Not set") + "</div>";
    html += '<div class="vp-line"><b>Pickup:</b> ' + (v.pickup_location ? esc(v.pickup_location) : "Not set") + "</div>";
    var freeVan = Number(v.price_cents) === 0;
    html += '<div class="vp-line"><b>Price:</b> ' + (freeVan ? "Free (members reserve in the Hub)" : v.price_cents != null ? esc(money(v.price_cents)) + " per seat" : "Not set") + "</div>";
    html += '<div class="vp-line"><b>Zeffy link:</b> ' + (freeVan && !safeHttps(v.payment_url) ? "Not needed for a free van" : safeHttps(v.payment_url) ? '<a href="' + esc(v.payment_url) + '" target="_blank" rel="noopener">' + esc(v.payment_url) + "</a>" : "Not set") + "</div>";
    html += '<div class="vp-seats">' + taken + " of " + cap + " seats taken (" + (Number(v.seats_paid) || 0) + " paid, " + Math.max(0, taken - (Number(v.seats_paid) || 0)) + " reserved in the Hub)</div>";
    var driver = v.driver_display ? esc(v.driver_display) : "Driver needed";
    if (v.driver_clover_status) driver += ' <span class="vp-bonus">(60 Clover request: ' + esc(v.driver_clover_status) + ")</span>";
    html += '<div class="vp-line"><b>Driver:</b> ' + driver + "</div>";
    (v.driver_offers || []).forEach(function (o) {
      html += '<div class="vp-actions"><span>' + esc(o.member_name || "A member") + " offered to drive" + (o.note ? ": " + esc(o.note) : "") + "</span>" +
        '<button type="button" class="btn btn-green vp-offer" data-offer="' + esc(o.id) + '" data-confirm="1">Confirm driver</button>' +
        '<button type="button" class="btn vp-offer" data-offer="' + esc(o.id) + '" data-confirm="0">Decline</button></div>';
    });
    html += '<div class="vp-actions">' +
      '<button type="button" class="btn vp-edit" data-van="' + esc(v.id) + '">Edit</button>' +
      (v.status !== "open" ? '<button type="button" class="btn btn-green vp-open" data-van="' + esc(v.id) + '">Open seat sales</button>' : "") +
      (v.status === "open" ? '<button type="button" class="btn vp-close" data-van="' + esc(v.id) + '">Close seat sales</button>' : "") +
      '<button type="button" class="btn vp-delete" data-van="' + esc(v.id) + '">Delete</button></div>';
    html += '<details class="vp-riders"' + (taken > 0 ? " open" : "") + '><summary><b>Rider manifest</b></summary>' + ridersHtml(v) + "</details>";
    html += "</div>";
    return html;
  }

  function exceptionsHtml(list) {
    if (!list || !list.length) return "";
    return '<h3 style="margin:16px 0 6px;color:#8a2b1d;font-family:var(--display);">Payments that need an officer</h3>' +
      '<p class="vp-help" style="margin:0 0 8px;">These Zeffy payments matched a van but could not get seats, usually because the van was full or closed. Refund or move the rider in Zeffy, then mark it resolved.</p>' +
      '<div class="vp-tablewrap"><table class="vp-table vp-exceptions"><thead><tr><th>Van</th><th>Payer</th><th>Seats</th><th>Amount</th><th>Why</th><th></th></tr></thead><tbody>' +
      list.map(function (x) {
        var why = x.reason === "van_full" ? "Van was full" : x.reason === "van_not_open" ? "Van was not open" : esc(x.reason || "");
        return "<tr><td>" + esc(x.van_name || "") + "</td><td>" + esc(x.payer_name || "") + (x.payer_email ? "<br>" + esc(x.payer_email) : "") +
          "</td><td>" + esc(x.seats) + "</td><td>" + esc(x.amount_cents != null ? money(x.amount_cents) : "") + "</td><td>" + why +
          '</td><td><button type="button" class="btn vp-resolve" data-exc="' + esc(x.id) + '">Mark resolved</button></td></tr>';
      }).join("") + "</tbody></table></div>";
  }

  // Keep what an officer typed when the desk repaints (a refresh, a save error).
  function keepTyping() {
    var f = document.getElementById("vpForm");
    if (f && f.getAttribute("data-dirty") === "1" && !formDraft) formDraft = readForm();
  }

  function clearTyping() {
    formDraft = null;
    var f = document.getElementById("vpForm");
    if (f) f.removeAttribute("data-dirty");
  }

  function renderOfficer() {
    var desk = document.getElementById("vanOfficerDesk");
    if (!desk) return;
    keepTyping();
    injectCss();
    var m = officerModel || { vans: [] };
    if (m.ok === false) {
      desk.innerHTML = '<p class="empty">' + esc(m.message || "Officers only.") + "</p>";
      return;
    }
    var vans = Array.isArray(m.vans) ? m.vans : [];
    desk.innerHTML =
      '<h3 class="vp-officer-head">Officer controls</h3><p class="vp-help" style="margin:0 0 12px;">Only officers see this part of the card.</p>' +
      (m.mockNote ? '<p class="vp-msg" data-mock-note>' + esc(m.mockNote) + "</p>" : "") +
      (officerMsg ? '<p class="vp-msg ' + esc(officerMsgKind) + '" role="status" id="vpOfficerMsg">' + esc(officerMsg) + "</p>" : "") +
      exceptionsHtml(m.exceptions) +
      formHtml() +
      '<h3 style="margin:18px 0 8px;color:var(--green-800);font-family:var(--display);">Vans</h3>' +
      (vans.length ? vans.map(officerVanHtml).join("") : '<p class="empty">No vans yet. Post one above.</p>');
    wireOfficer(desk);
  }

  function wireOfficer(desk) {
    var form = desk.querySelector("#vpForm");
    if (form) {
      form.addEventListener("submit", function (e) { e.preventDefault(); saveVan(); });
      form.addEventListener("input", function () { form.setAttribute("data-dirty", "1"); });
      form.addEventListener("change", function () { form.setAttribute("data-dirty", "1"); });
      if (formDraft) form.setAttribute("data-dirty", "1");
    }
    var cancel = desk.querySelector("#vpCancelEdit");
    if (cancel) cancel.addEventListener("click", function () { editingId = ""; clearTyping(); setOfficerMsg(""); renderOfficer(); });
    desk.querySelectorAll(".vp-edit").forEach(function (b) {
      b.addEventListener("click", function () {
        editingId = b.getAttribute("data-van") || "";
        clearTyping();
        setOfficerMsg("");
        renderOfficer();
        var f = document.getElementById("vpForm");
        if (f && f.scrollIntoView) f.scrollIntoView({ block: "start" });
      });
    });
    desk.querySelectorAll(".vp-open").forEach(function (b) {
      b.addEventListener("click", function () { setStatus(b.getAttribute("data-van"), "open"); });
    });
    desk.querySelectorAll(".vp-close").forEach(function (b) {
      b.addEventListener("click", function () { setStatus(b.getAttribute("data-van"), "closed"); });
    });
    desk.querySelectorAll(".vp-delete").forEach(function (b) {
      b.addEventListener("click", function () { deleteVan(b.getAttribute("data-van")); });
    });
    desk.querySelectorAll(".vp-offer").forEach(function (b) {
      b.addEventListener("click", function () { decideOffer(b.getAttribute("data-offer"), b.getAttribute("data-confirm") === "1"); });
    });
    desk.querySelectorAll(".vp-resolve").forEach(function (b) {
      b.addEventListener("click", function () { resolveException(b.getAttribute("data-exc")); });
    });
  }

  function readForm() {
    function val(id) { var el = document.getElementById(id); return el ? String(el.value || "").trim() : ""; }
    var priceText = val("vpPrice");
    var priceCents = priceText === "" ? null : Math.round(Number(priceText) * 100);
    var whenText = val("vpWhen");
    var pri = document.getElementById("vpPriority");
    return {
      id: editingId || null,
      van_name: val("vpName"),
      event_id: val("vpEvent") || null,
      departure_at: whenText ? fromEtInput(whenText) : null,
      pickup_location: val("vpPickup") || null,
      capacity: val("vpCap") === "" ? 30 : parseInt(val("vpCap"), 10),
      price_cents: priceCents,
      payment_url: val("vpUrl") || null,
      driver_member_id: val("vpDriver") || null,
      driver_name: val("vpDriver") ? null : (val("vpDriverName") || null),
      priority_driver: pri ? !!pri.checked : true,
      notes: val("vpNotes") || null
    };
  }

  function capacityGuard(p) {
    if (!p.id) return "";
    var v = findOfficerVan(p.id);
    var taken = v ? (Number(v.seats_taken) || 0) : 0;
    if (p.capacity < taken) {
      return "This van already has " + taken + " seats taken. Capacity can not go below " + taken + ". Cancel or move riders first if you need fewer seats.";
    }
    return "";
  }

  function switchNote(p) {
    var v = p.id ? findOfficerVan(p.id) : null;
    if (!v) return "";
    var paidSeats = Number(v.seats_paid) || 0;
    var heldSeats = Math.max(0, (Number(v.seats_taken) || 0) - paidSeats);
    if (Number(v.price_cents) > 0 && p.price_cents === 0 && paidSeats > 0) {
      return " The " + paidSeats + " paid seats stay on the van. Turn off the Zeffy campaign so no one pays after this.";
    }
    if (Number(v.price_cents) === 0 && p.price_cents > 0 && heldSeats > 0) {
      return " The " + heldSeats + " free seats reserved earlier stay on the van. New seats are sold on Zeffy.";
    }
    return "";
  }

  function validate(p) {
    if (!p.van_name) return "Add a van name.";
    if (!(p.capacity >= 1 && p.capacity <= 60)) return "Capacity must be between 1 and 60 seats.";
    var cap = capacityGuard(p);
    if (cap) return cap;
    if (p.price_cents != null && !(p.price_cents >= 0)) return "Price must be zero or more.";
    if (p.payment_url && !/^https:\/\/(www\.)?zeffy\.com\//i.test(p.payment_url)) return "Use the Zeffy campaign link, starting with https://www.zeffy.com/.";
    return "";
  }

  async function callOfficer(fn, args) {
    var c = client();
    if (!c || typeof c.rpc !== "function") throw new Error("Still connecting. Try again in a moment.");
    var res = await c.rpc(fn, args);
    if (res.error) throw res.error;
    return res.data || {};
  }

  async function saveVan() {
    var p = readForm();
    formDraft = p;
    var bad = validate(p);
    if (bad) {
      setOfficerMsg(bad, "error");
      renderOfficer();
      return;
    }
    var note = switchNote(p);
    var wasOpen = p.id && findOfficerVan(p.id) && findOfficerVan(p.id).status === "open";
    if (wasOpen && p.price_cents > 0 && !p.payment_url) {
      setOfficerMsg("This van is open. A paid van needs its own Zeffy link. Add the link, or close seat sales first.", "error");
      renderOfficer();
      return;
    }
    var btn = document.getElementById("vpSave");
    if (btn) btn.disabled = true;
    try {
      if (global.__kosOfficerVanpoolsLocked) {
        var vans = officerModel.vans || (officerModel.vans = []);
        var row = editingId ? findOfficerVan(editingId) : null;
        if (!row) { row = { id: "mock-" + (vans.length + 1), status: "draft", seats_taken: 0, seats_paid: 0, riders: [], driver_offers: [] }; vans.push(row); }
        Object.keys(p).forEach(function (k) { if (k !== "id") row[k] = p[k]; });
        var ev = (officerModel.events || []).filter(function (e) { return String(e.id) === String(p.event_id); })[0];
        row.event_name = ev ? ev.name : "";
        var mem = (officerModel.members || []).filter(function (x) { return String(x.id) === String(p.driver_member_id); })[0];
        row.driver_display = mem ? mem.name : (p.driver_name || "");
        editingId = "";
        clearTyping();
        setOfficerMsg("Van saved." + note, "success");
        renderOfficer();
        return;
      }
      var d = await callOfficer("officer_save_vanpool", { p: p });
      if (d.ok === false) { setOfficerMsg(d.message || "Could not save the van.", "error"); renderOfficer(); return; }
      editingId = "";
      clearTyping();
      setOfficerMsg(d.message || "Van saved.", "success");
      await refreshOfficer();
    } catch (e) {
      setOfficerMsg((e && e.message) || "Could not save the van.", "error");
      renderOfficer();
    }
  }

  function openConfirmText(v) {
    return [
      "Open seat sales for this van?",
      "",
      "Name: " + (v.van_name || ""),
      "Date and time: " + (v.departure_at ? whenEt(v.departure_at) : "Not set"),
      "Pickup location: " + (v.pickup_location || "Not set"),
      "Price: " + (Number(v.price_cents) === 0 ? "Free" : v.price_cents != null ? money(v.price_cents) + " per seat" : "Not set"),
      "Zeffy link: " + (Number(v.price_cents) === 0 ? "Not needed for a free van" : (v.payment_url || "Not set")),
      "",
      (Number(v.price_cents) === 0
        ? "Members will see a Reserve a free seat button right away."
        : "Members will see a Buy a seat on Zeffy button right away.") + " Check every line before you open."
    ].join("\n");
  }

  function missingForOpen(v) {
    var miss = [];
    if (!v.departure_at) miss.push("departure date and time");
    if (!v.pickup_location) miss.push("pickup location");
    if (v.price_cents == null) miss.push("price");
    if (Number(v.price_cents) > 0 && !safeHttps(v.payment_url)) miss.push("Zeffy campaign link (or set the price to $0)");
    if (!(Number(v.capacity) > 0)) miss.push("capacity");
    return miss;
  }

  async function setStatus(id, status) {
    var v = findOfficerVan(id);
    if (!v) return;
    if (status === "open") {
      var miss = missingForOpen(v);
      if (miss.length) {
        setOfficerMsg("Before opening, add the " + miss.join(", ") + ".", "error");
        renderOfficer();
        return;
      }
      if (!global.confirm(openConfirmText(v))) return;
    } else if (status === "closed") {
      if (!global.confirm("Close seat sales for " + (v.van_name || "this van") + "? Paid riders keep their seats. Also turn off the Zeffy campaign so no one pays after this.")) return;
    }
    try {
      if (global.__kosOfficerVanpoolsLocked) {
        v.status = status;
        setOfficerMsg(status === "open" ? "Seat sales are open." : "Seat sales are closed.", "success");
        renderOfficer();
        return;
      }
      var d = await callOfficer("officer_set_vanpool_status", { p_id: id, p_status: status });
      setOfficerMsg(d.message || (d.ok === false ? "Could not change the van." : "Saved."), d.ok === false ? "error" : "success");
      await refreshOfficer();
    } catch (e) {
      setOfficerMsg((e && e.message) || "Could not change the van.", "error");
      renderOfficer();
    }
  }

  async function deleteVan(id) {
    var v = findOfficerVan(id);
    if (!v) return;
    if ((Number(v.seats_paid) || 0) > 0) {
      setOfficerMsg("This van has paid riders. Close seat sales instead of deleting it.", "error");
      renderOfficer();
      return;
    }
    if (!global.confirm("Delete " + (v.van_name || "this van") + "? This cannot be undone.")) return;
    try {
      if (global.__kosOfficerVanpoolsLocked) {
        officerModel.vans = (officerModel.vans || []).filter(function (x) { return String(x.id) !== String(id); });
        setOfficerMsg("Van deleted.", "success");
        renderOfficer();
        return;
      }
      var d = await callOfficer("officer_delete_vanpool", { p_id: id });
      setOfficerMsg(d.message || (d.ok === false ? "Could not delete the van." : "Van deleted."), d.ok === false ? "error" : "success");
      if (editingId === id) editingId = "";
      await refreshOfficer();
    } catch (e) {
      setOfficerMsg((e && e.message) || "Could not delete the van.", "error");
      renderOfficer();
    }
  }

  async function decideOffer(offerId, confirmIt) {
    if (!offerId) return;
    try {
      if (global.__kosOfficerVanpoolsLocked) {
        (officerModel.vans || []).forEach(function (v) {
          var o = (v.driver_offers || []).filter(function (x) { return String(x.id) === String(offerId); })[0];
          if (!o) return;
          v.driver_offers = v.driver_offers.filter(function (x) { return x !== o; });
          if (confirmIt) { v.driver_member_id = o.member_id; v.driver_display = o.member_name; if (v.priority_driver !== false) v.driver_clover_status = "pending"; }
        });
        setOfficerMsg(confirmIt ? "Driver confirmed. A 60 Clover request is waiting in Approvals." : "Offer declined.", "success");
        renderOfficer();
        return;
      }
      var d = await callOfficer("officer_decide_vanpool_driver_offer", { p_offer_id: offerId, p_confirm: !!confirmIt });
      setOfficerMsg(d.message || (d.ok === false ? "Could not save." : "Saved."), d.ok === false ? "error" : "success");
      await refreshOfficer();
    } catch (e) {
      setOfficerMsg((e && e.message) || "Could not save.", "error");
      renderOfficer();
    }
  }

  async function resolveException(id) {
    if (!id) return;
    var note = global.prompt ? global.prompt("What did you do? For example: refunded in Zeffy, or moved to another van.", "") : "";
    if (note === null) return;
    try {
      if (global.__kosOfficerVanpoolsLocked) {
        officerModel.exceptions = (officerModel.exceptions || []).filter(function (x) { return String(x.id) !== String(id); });
        setOfficerMsg("Marked resolved.", "success");
        renderOfficer();
        return;
      }
      var d = await callOfficer("officer_vanpool_resolve_exception", { p_id: id, p_note: note || null });
      setOfficerMsg(d.message || (d.ok === false ? "Could not save." : "Marked resolved."), d.ok === false ? "error" : "success");
      await refreshOfficer();
    } catch (e) {
      setOfficerMsg((e && e.message) || "Could not save.", "error");
      renderOfficer();
    }
  }

  async function refreshOfficer() {
    if (global.__kosOfficerVanpoolsLocked) {
      officerModel = global.__kosOfficerVanpools || { vans: [] };
      renderOfficer();
      return;
    }
    var c = client();
    if (!c || typeof c.rpc !== "function") {
      var desk = document.getElementById("vanOfficerDesk");
      if (desk) desk.innerHTML = '<p class="empty">Sign in to load van pools.</p>';
      return;
    }
    try {
      var res = await c.rpc("officer_vanpools");
      if (global.__kosOfficerVanpoolsLocked) { officerModel = global.__kosOfficerVanpools; renderOfficer(); return; }
      if (res.error) throw res.error;
      officerModel = res.data || { vans: [] };
      if (officerModel.ok === false) { removeOfficerDesk(); return; }
      renderOfficer();
    } catch (e) {
      var d2 = document.getElementById("vanOfficerDesk");
      if (d2) d2.innerHTML = '<p class="empty">Could not load van pools.</p>';
    }
  }

  var officerAccess = false;

  function ensureOfficerDesk() {
    var card = document.getElementById("vanCard");
    if (!card) return null;
    var desk = document.getElementById("vanOfficerDesk");
    if (desk) return desk;
    var body = card.querySelector(".app-body") || card;
    desk = document.createElement("div");
    desk.id = "vanOfficerDesk";
    desk.innerHTML = '<p class="empty">Loading officer controls…</p>';
    body.appendChild(desk);
    return desk;
  }

  function removeOfficerDesk() {
    var desk = document.getElementById("vanOfficerDesk");
    if (desk && desk.parentNode) desk.parentNode.removeChild(desk);
  }

  // Officers manage vans inside the Parade tab's Van Pools card. Members never get the controls,
  // and every officer RPC checks access on the server as well.
  function setOfficerAccess(on) {
    officerAccess = !!on;
    if (!officerAccess) { removeOfficerDesk(); return; }
    paintOfficer();
  }

  function paintOfficer() {
    if (!officerAccess) return;
    injectCss();
    if (!ensureOfficerDesk()) return;
    refreshOfficer();
  }

  global.__kosHubSetVanpools = function (payload) {
    global.__kosVanpools = payload || { vans: [] };
    global.__kosVanpoolsLocked = true;
    memberMsg = {};
    renderMember(global.__kosVanpools);
  };

  global.__kosHubSetOfficerVanpools = function (payload) {
    global.__kosOfficerVanpools = payload || { vans: [], events: [], members: [], exceptions: [] };
    global.__kosOfficerVanpoolsLocked = true;
    officerModel = global.__kosOfficerVanpools;
    setOfficerMsg("");
    if (officerAccess) { injectCss(); ensureOfficerDesk(); }
    renderOfficer();
  };

  global.kosVanpools = {
    refreshMember: refreshMember,
    refreshOfficer: refreshOfficer,
    paintOfficer: paintOfficer,
    setOfficerAccess: setOfficerAccess,
    renderMember: renderMember,
    renderOfficer: renderOfficer,
    _whenEt: whenEt,
    _fromEtInput: fromEtInput,
    _toEtInput: toEtInput,
    _openConfirmText: openConfirmText
  };
})(typeof window !== "undefined" ? window : this);
