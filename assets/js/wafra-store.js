/* =====================================================================
   WAFRA SHARED STORE & ORDER HELPERS (assets/js/wafra-store.js)
   Single source of truth shared by payment.html, card-payment.html,
   track-delivery.html, and account.html.

   Exposes window.Wafra for:
     - Partner charities metadata & placeholder image
     - Local/session storage helpers for profile, addresses, cart, orders,
       notifications, and preferences
     - Pending card payment confirmation state & simulated delivery stages
     - Shared order line / summary row markup and toast notifications
   Note: Card numbers and CVCs are NEVER stored anywhere.
   ===================================================================== */

(function () {
  "use strict";

  const CHARITIES = {
    "egyptian-food-bank": { name: "Egyptian Food Bank",    arabic: "بنك الطعام المصري",    logo: "assets/images/logobankeltaam.webp" },
    "misr-el-kheir":      { name: "Misr El Kheir",         arabic: "مؤسسة مصر الخير",      logo: "assets/images/logomasrelkherir.webp" },
    "resala":             { name: "Resala Charity",        arabic: "جمعية رسالة",          logo: "assets/images/logoresala.webp" },
    "al-orman":           { name: "Al Orman Association",  arabic: "جمعية الأورمان",       logo: "assets/images/logo-elorman.webp" },
    "red-crescent":       { name: "Egyptian Red Crescent", arabic: "الهلال الأحمر المصري", logo: "assets/images/logo-elhelal.webp" },
    "life-makers":        { name: "Life Makers",           arabic: "صناع الحياة",          logo: "assets/images/logolifemakers.webp" },
    "ahl-masr":           { name: "Ahl Masr Foundation",   arabic: "مؤسسة أهل مصر",        logo: "assets/images/logoahlmasr.webp" }
  };

  /* ---------- Storage Helpers ---------- */

  function readJSON(key, fallback) {
    try {
      const v = JSON.parse(localStorage.getItem(key));
      return v == null ? fallback : v;
    } catch (e) {
      return fallback;
    }
  }

  // Like readJSON, but throws when saved JSON is corrupted (for error states)
  function loadJSON(key, fallback) {
    const raw = localStorage.getItem(key);
    if (raw == null) return fallback;
    return JSON.parse(raw);
  }

  // Returns false if the browser refused to save (e.g., storage quota full)
  function writeJSON(key, value) {
    try {
      localStorage.setItem(key, JSON.stringify(value));
      return true;
    } catch (e) {
      return false;
    }
  }

  function read(key, fallback) {
    try {
      const value = sessionStorage.getItem(key);
      return value ? JSON.parse(value) : fallback;
    } catch (e) {
      return fallback;
    }
  }

  function write(key, value) {
    try {
      sessionStorage.setItem(key, JSON.stringify(value));
    } catch (e) {}
  }

  /* ---------- Profile ---------- */

  const DEFAULT_PROFILE = {
    firstName: "Wafra",
    lastName: "User",
    email: "",
    phone: "",
    dob: "",
    photo: "",
    memberSince: new Date().toISOString()
  };

  function syncSupabaseProfile(onSynced) {
    if (!window.getWafraUserProfile) return;
    window.getWafraUserProfile().then(function (userProf) {
      if (!userProf) return;
      var rawName = String(userProf.name || "").trim();
      if (!rawName && userProf.email) rawName = userProf.email.split("@")[0];
      if (!rawName) rawName = "Wafra User";
      var parts = rawName.split(/\s+/);
      var prev = readJSON("wafra_profile", {}) || {};
      var prevEmail = String(prev.email || "").toLowerCase();
      var nextEmail = String(userProf.email || prev.email || "");
      var emailChanged = !!(nextEmail && prevEmail && prevEmail !== nextEmail.toLowerCase());
      var updated = Object.assign({}, DEFAULT_PROFILE, prev, {
        firstName: parts[0] || "Wafra",
        lastName: parts.slice(1).join(" "),
        email: nextEmail,
        phone: userProf.phone || prev.phone || "",
        memberSince: userProf.created_at || prev.memberSince || new Date().toISOString()
      });
      writeJSON("wafra_profile", updated);

      var addrs = readJSON("wafra_addresses", null);
      if (Array.isArray(addrs) && addrs.length) {
        var changed = false;
        addrs = addrs.map(function (a) {
          var fn = String(a.fullName || "").trim();
          if (emailChanged || !fn || /^sarah?\s+ahmed$/i.test(fn) || fn === "User" || fn === "Wafra User") {
            a = Object.assign({}, a, { fullName: rawName });
            if (userProf.phone) a.phone = userProf.phone;
            changed = true;
          }
          return a;
        });
        if (changed) writeJSON("wafra_addresses", addrs);
      }

      if (typeof onSynced === "function") onSynced(updated, rawName);
    }).catch(function () {});
  }

  function getProfile() { return Object.assign({}, DEFAULT_PROFILE, readJSON("wafra_profile", {})); }
  function saveProfile(profile) { return writeJSON("wafra_profile", profile); }
  function fullName(p) { return (p.firstName + " " + p.lastName).trim(); }
  function initials(p) { return ((p.firstName[0] || "") + (p.lastName[0] || "")).toUpperCase(); }

  // "1001234567" -> "+20 100 123 4567"
  function formatPhone(digits) {
    const d = String(digits || "").replace(/\D/g, "").replace(/^(20|0)/, "");
    return d ? "+20 " + d.slice(0, 3) + " " + d.slice(3, 6) + " " + d.slice(6) : "";
  }

  /* ---------- Addresses ---------- */

  function normalizeAddress(a) {
    return Object.assign({ floor: "", apartment: "", instructions: "" }, a, {
      governorate: a.governorate || a.city || "Cairo"
    });
  }

  function getAddresses() {
    let list = readJSON("wafra_addresses", null);
    if (!Array.isArray(list) || !list.length) {
      const p = getProfile();
      list = [{
        id: "home",
        label: "Home",
        fullName: fullName(p),
        phone: p.phone,
        governorate: "Cairo",
        area: "Nasr City",
        street: "12 Example Street",
        building: "12",
        floor: "3",
        apartment: "8",
        instructions: "Please ring the bell twice.",
        isDefault: true
      }];
    }
    return list.map(normalizeAddress);
  }

  function saveAddresses(list) { return writeJSON("wafra_addresses", list); }

  function buildingText(a) { return /^\d+[a-z]?$/i.test(a.building) ? "Building " + a.building : a.building; }

  function floorText(a) {
    const parts = [];
    if (a.floor) parts.push(/^\d+$/.test(a.floor) ? "Floor " + a.floor : a.floor);
    if (a.apartment) parts.push(/^\d+[a-z]?$/i.test(a.apartment) ? "Apartment " + a.apartment : a.apartment);
    return parts.join(", ");
  }

  function getAddress() {
    const list = getAddresses();
    const a = list.find(function (x) { return x.isDefault; }) || list[0];
    return Object.assign({}, a, {
      phone: formatPhone(a.phone),
      city: a.governorate,
      country: "Egypt, " + a.governorate,
      building: buildingText(a),
      floor: floorText(a)
    });
  }

  /* ---------- Orders & Delivery Progress ---------- */

  function getOrders() { return readJSON("wafra_orders", []); }
  function loadOrders() {
    const v = loadJSON("wafra_orders", []);
    if (!Array.isArray(v)) throw new Error("bad orders");
    return v;
  }
  function saveOrders(list) { return writeJSON("wafra_orders", list.slice(0, 50)); }

  // Simulated delivery stages: 0 confirmed · 1 preparing · 2 on the way · 3 delivered
  const TRACK_TIMES = { confirm: 4000, prepare: 12000, ride: 60000 };
  const STAGE_AT = [
    0,
    TRACK_TIMES.confirm,
    TRACK_TIMES.confirm + TRACK_TIMES.prepare,
    TRACK_TIMES.confirm + TRACK_TIMES.prepare + TRACK_TIMES.ride
  ];

  function isPendingCardOrder(order) {
    return !!(order && order.method === "card" && !order.paid && !order.cancelled && (order.awaitingAdminConfirmation || order.cardSubmitted));
  }

  function orderStage(order) {
    if (isPendingCardOrder(order)) return 0;
    const baseTime = (order && order.confirmedAt) || (order && order.placedAt) || Date.now();
    const t = Date.now() - baseTime;
    for (let s = 3; s > 0; s--) if (t >= STAGE_AT[s]) return s;
    return 0;
  }

  function donationId(order) { return "DON-" + String(order.id).replace(/^WF-/, ""); }

  function charityText(order) {
    const c = order.choice;
    return c && c.charity && c.charity.name ? c.charity.name : "Wafra's recommended charity";
  }

  /* ---------- Notifications ---------- */

  const DEFAULT_PREFS = { orders: true, donations: true, payments: true, account: true, promos: false, web: true, email: true };
  function getPrefs() { return Object.assign({}, DEFAULT_PREFS, readJSON("wafra_prefs", {})); }

  function getNotifications() {
    return readJSON("wafra_notifications", [
      {
        id: "welcome",
        icon: "heart",
        kind: "account",
        title: "Welcome to Wafra!",
        text: "Explore meals near you or donate a meal to someone in need.",
        time: Date.parse("2026-03-01T10:00:00"),
        read: true,
        link: "explore-meals.html"
      }
    ]);
  }

  function loadNotifications() {
    const v = loadJSON("wafra_notifications", null);
    if (v !== null && !Array.isArray(v)) throw new Error("bad notifications");
    return getNotifications();
  }

  function saveNotifications(list) {
    list.sort(function (a, b) { return b.time - a.time; });
    const ok = writeJSON("wafra_notifications", list.slice(0, 60));
    updateNotifDot();
    return ok;
  }

  function addNotification(n) {
    const prefs = getPrefs();
    if (prefs.web === false) return;
    if (n.kind && prefs[n.kind] === false) return;
    const list = getNotifications();
    list.push(Object.assign({
      id: "n" + Date.now() + Math.random().toString(36).slice(2, 6),
      time: Date.now(),
      read: false
    }, n));
    saveNotifications(list);
  }

  // Saves a placed order in local order history (My Orders / My Donations) + initial notifications
  function recordOrder(order) {
    const awaitingAdmin = isPendingCardOrder(order);
    order.notified = awaitingAdmin ? -1 : 0;
    const orders = getOrders().filter(function (o) { return o.id !== order.id; });
    orders.unshift(order);
    saveOrders(orders);

    if (awaitingAdmin) {
      addNotification({
        kind: "payments",
        icon: "card",
        title: "Payment Submitted",
        text: "Your " + (order.cardBrand || "card") + " payment of " + money(order.personalTotal + order.donationTotal) + " for order #" + order.id + " is waiting for admin confirmation.",
        link: order.personal.length ? "track:" + order.id : "donation:" + order.id
      });
      return;
    }

    if (order.personal.length) {
      addNotification({
        kind: "orders",
        icon: "clipboard",
        title: "Order Confirmed",
        text: "Your order #" + order.id + " has been confirmed" + (order.method === "cash" ? ". You’ll pay in cash on delivery." : " and is being prepared."),
        link: "order:" + order.id
      });
    }
    if (order.method === "card") {
      addNotification({
        kind: "payments",
        icon: "card",
        title: "Payment Successful",
        text: "Your payment of " + money(order.personalTotal + order.donationTotal) + " for order #" + order.id + " was processed successfully.",
        link: order.personal.length ? "order:" + order.id : "donation:" + order.id
      });
    }
    if (order.donation.length) {
      addNotification({
        kind: "donations",
        icon: "heart",
        title: "Donation Confirmed",
        text: "Your meal donation #" + donationId(order) + " has been confirmed and will support " + charityText(order) + ".",
        link: "donation:" + order.id
      });
    }
  }

  // Adds "being prepared / on the way / delivered" notifications as confirmed orders advance
  function syncOrderNotifications() {
    const orders = getOrders();
    let changed = false;

    orders.forEach(function (o) {
      if (o.cancelled || isPendingCardOrder(o)) return;
      const stage = orderStage(o);
      const done = typeof o.notified === "number" ? o.notified : 0;
      if (stage <= done) return;

      const baseTime = o.confirmedAt || o.placedAt || Date.now();
      for (let s = Math.max(1, done + 1); s <= stage; s++) {
        const time = baseTime + STAGE_AT[s];
        if (o.personal.length) {
          const msg = [
            null,
            ["chef", "Your Order Is Being Prepared", "The restaurant has started preparing your order #" + o.id + "."],
            ["scooter", "Your Order Is On The Way", "Your order #" + o.id + " is on its way. Follow its progress on the tracking page."],
            ["check", "Order Delivered", "Your order #" + o.id + " has been delivered. Enjoy your meal!"]
          ][s];
          addNotification({
            kind: "orders",
            icon: msg[0],
            title: msg[1],
            text: msg[2],
            time: time,
            link: s === 2 ? "track:" + o.id : "order:" + o.id
          });
        }
        if (s === 3 && o.donation.length) {
          addNotification({
            kind: "donations",
            icon: "heart",
            title: "Donation Completed",
            time: time,
            text: "Your donated meals (#" + donationId(o) + ") were delivered to " + charityText(o) + ". Thank you!",
            link: "donation:" + o.id
          });
        }
      }
      o.notified = stage;
      changed = true;
    });

    if (changed) saveOrders(orders);
  }

  function unreadCount() {
    return getNotifications().filter(function (n) { return !n.read; }).length;
  }

  function updateNotifDot() {
    const n = unreadCount();
    document.querySelectorAll(".notif-dot").forEach(function (dot) { dot.hidden = n === 0; });
  }

  /* ---------- Cart & Formatting ---------- */

  const PLACEHOLDER = "data:image/svg+xml;utf8," + encodeURIComponent(
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 80 80"><rect width="80" height="80" fill="#DCE1D4"/>' +
    '<g fill="none" stroke="#7D8866" stroke-width="3" stroke-linecap="round" stroke-linejoin="round">' +
    '<path d="M28 24v14a4 4 0 0 0 4 4v14M36 24v14M44 24v14"/><path d="M54 24c-4 4-4 14 0 18v14"/></g></svg>'
  );

  function esc(text) {
    return String(text).replace(/[&<>"']/g, function (c) {
      return { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c];
    });
  }

  function money(number) { return "EGP " + Number(number).toLocaleString("en-US"); }
  function subtotal(list) { return list.reduce(function (t, i) { return t + i.price * i.qty; }, 0); }
  function quantity(list) { return list.reduce(function (t, i) { return t + i.qty; }, 0); }

  function readLocal(key) {
    try {
      const v = JSON.parse(localStorage.getItem(key));
      return Array.isArray(v) ? v : null;
    } catch (e) {
      return null;
    }
  }

  function source() {
    try { return localStorage.getItem("wafra_checkout_source") === "direct" ? "direct" : "cart"; }
    catch (e) { return "cart"; }
  }

  function normalize(i) {
    return {
      id: i.id,
      menuItemId: i.menuItemId || null,
      partnerId: i.partnerId || null,
      city: i.city || "",
      unavailable: Boolean(i.unavailable),
      name: i.name,
      business: i.from || i.business || "",
      price: Number(i.price) || 0,
      qty: Number(i.qty) || 1,
      image: i.img || i.image || "",
      details: i.details || "",
      unit: i.unit || "",
      mode: i.mode
    };
  }

  function getCart() {
    const list = (source() === "direct" ? readLocal("wafra_checkout") : readLocal("wafra_cart")) || readLocal("wafra_checkout") || [];
    return {
      personal: list.filter(function (i) { return i.mode !== "donate"; }).map(normalize),
      donation: list.filter(function (i) { return i.mode === "donate"; }).map(normalize)
    };
  }

  function clearCart() {
    try {
      if (source() === "cart") {
        localStorage.removeItem("wafra_cart");
      } else {
        const paidItems = readLocal("wafra_checkout") || [];
        const existingCart = readLocal("wafra_cart") || [];
        if (existingCart.length && paidItems.length) {
          const remaining = existingCart.slice();
          paidItems.forEach(function (paid) {
            const pMode = paid.mode === "donate" ? "donate" : "buy";
            const idx = remaining.findIndex(function (c) {
              const cMode = c.mode === "donate" ? "donate" : "buy";
              return String(c.id) === String(paid.id) && cMode === pMode;
            });
            if (idx !== -1) remaining.splice(idx, 1);
          });
          if (remaining.length) localStorage.setItem("wafra_cart", JSON.stringify(remaining));
          else localStorage.removeItem("wafra_cart");
        }
      }
      ["wafra_checkout", "wafra_checkout_order", "wafra_checkout_donation", "wafra_checkout_source"].forEach(function (k) {
        localStorage.removeItem(k);
      });
      sessionStorage.removeItem("wafraDonationChoice");
      sessionStorage.removeItem("wafraDeliveryNotes");
    } catch (e) {}
    window.dispatchEvent(new Event("wafra:cart-changed"));
  }

  function getChoice() {
    const choice = read("wafraDonationChoice", { mode: "wafra", charity: null });
    let charity = choice.charity;
    if (typeof charity === "string") {
      charity = CHARITIES[charity] ? Object.assign({ id: charity }, CHARITIES[charity]) : null;
    }
    return { mode: choice.mode === "own" && charity ? "own" : "wafra", charity: charity || null };
  }

  function lineHTML(item) {
    return (
      '<article class="order-line">' +
        '<img src="' + esc(item.image || PLACEHOLDER) + '" alt="' + esc(item.name) + '" onerror="this.onerror=null;this.src=Wafra.PLACEHOLDER" loading="lazy">' +
        '<div><p class="name">' + esc(item.name) + '</p><p class="biz">' + esc(item.business) + '</p>' +
          (item.details ? '<p class="biz">' + esc(item.details) + '</p>' : '') + '</div>' +
        '<span class="unit">' + money(item.price) + ' × ' + item.qty + '</span>' +
        '<span class="line-total">Item subtotal: <strong>' + money(item.price * item.qty) + '</strong></span>' +
      '</article>'
    );
  }

  function rowHTML(label, value, muted) {
    return '<div class="sum-row"><span>' + label + '</span><span' + (muted ? ' class="muted"' : '') + '>' + value + '</span></div>';
  }

  function toast(message) {
    let el = document.querySelector(".toast");
    if (!el) {
      el = document.createElement("div");
      el.className = "toast";
      el.setAttribute("role", "status");
      document.body.appendChild(el);
    }
    el.textContent = message;
    el.classList.add("show");
    clearTimeout(el._timer);
    el._timer = setTimeout(function () { el.classList.remove("show"); }, 2600);
  }

  window.Wafra = {
    CHARITIES: CHARITIES,
    PLACEHOLDER: PLACEHOLDER,
    readJSON: readJSON,
    loadJSON: loadJSON,
    writeJSON: writeJSON,
    getProfile: getProfile,
    saveProfile: saveProfile,
    fullName: fullName,
    initials: initials,
    formatPhone: formatPhone,
    syncSupabaseProfile: syncSupabaseProfile,
    getAddresses: getAddresses,
    saveAddresses: saveAddresses,
    getAddress: getAddress,
    buildingText: buildingText,
    floorText: floorText,
    getOrders: getOrders,
    loadOrders: loadOrders,
    saveOrders: saveOrders,
    recordOrder: recordOrder,
    isPendingCardOrder: isPendingCardOrder,
    orderStage: orderStage,
    TRACK_TIMES: TRACK_TIMES,
    donationId: donationId,
    charityText: charityText,
    getPrefs: getPrefs,
    getNotifications: getNotifications,
    loadNotifications: loadNotifications,
    saveNotifications: saveNotifications,
    addNotification: addNotification,
    syncOrderNotifications: syncOrderNotifications,
    unreadCount: unreadCount,
    updateNotifDot: updateNotifDot,
    read: read,
    write: write,
    esc: esc,
    money: money,
    subtotal: subtotal,
    quantity: quantity,
    getCart: getCart,
    clearCart: clearCart,
    getChoice: getChoice,
    lineHTML: lineHTML,
    rowHTML: rowHTML,
    toast: toast
  };
})();
