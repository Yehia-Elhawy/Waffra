/* =====================================================================
   WAFRA (وفرة) — SHARED ADMIN HELPER
   Live Supabase only. No demo records and no localStorage data.
   Loaded after supabaseClient.js by admin.html, business-admin.html,
   charity.html. Exposes window.WafraAdmin.
   ===================================================================== */

(function () {
  "use strict";

  var ROLE_LABELS = {
    admin: "Website Admin",
    partner: "Business Admin",
    charity: "Charity Admin",
    customer: "Customer"
  };

  var state = {
    profile: null,
    role: "",
    live: false,
    blocked: false,
    reason: ""
  };

  /* -------------------------------------------------------------------
     Small utilities
     ------------------------------------------------------------------- */

  function esc(value) {
    return String(value == null ? "" : value)
      .replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;").replace(/'/g, "&#39;");
  }

  function money(value) {
    return "EGP " + Number(value || 0).toLocaleString("en-US");
  }

  function dateLabel(value) {
    if (!value) return "—";
    var d = new Date(value);
    if (isNaN(d.getTime())) return String(value);
    return d.toLocaleDateString("en-GB", { day: "2-digit", month: "short", year: "numeric" });
  }

  function timeAgo(value) {
    if (!value) return "—";
    var d = new Date(value).getTime();
    if (isNaN(d)) return String(value);
    var mins = Math.max(0, Math.round((Date.now() - d) / 60000));
    if (mins < 1) return "just now";
    if (mins < 60) return mins + " min ago";
    var hours = Math.round(mins / 60);
    if (hours < 24) return hours + " hr ago";
    return dateLabel(value);
  }

  function badge(value) {
    var key = String(value || "").toLowerCase().replace(/\s+/g, "_");
    return '<span class="badge ' + esc(key) + '">' + esc(String(value || "—").replace(/_/g, " ")) + "</span>";
  }

  function initials(name) {
    return String(name || "W").trim().split(/\s+/).slice(0, 2).map(function (part) { return part.charAt(0).toUpperCase(); }).join("");
  }

  function toast(message, kind) {
    var el = document.getElementById("wafra-admin-toast");
    if (!el) {
      el = document.createElement("div");
      el.id = "wafra-admin-toast";
      el.className = "admin-toast";
      el.setAttribute("role", "status");
      document.body.appendChild(el);
    }
    el.className = "admin-toast" + (kind === "error" ? " error" : "");
    el.textContent = message;
    window.clearTimeout(el._timer);
    el._timer = window.setTimeout(function () { el.remove(); }, 4200);
  }

  function reportError(error, context) {
    if (!error) return;
    var message = error.message || String(error);
    console.warn("WafraAdmin " + context + ":", message);
    toast(context + " failed: " + message, "error");
  }

  function emptyRow(colspan, message) {
    return '<tr><td colspan="' + colspan + '" class="empty">' + esc(message) + "</td></tr>";
  }

  /* -------------------------------------------------------------------
     Supabase wrappers — active only after an authorised session resolves.
     ------------------------------------------------------------------- */

  /* PostgREST returns an array for to-many embeds and an object for to-one
     embeds (e.g. payments because orders.payment records are unique). */
  function asList(value) {
    if (Array.isArray(value)) return value;
    return value ? [value] : [];
  }

  async function fetchRows(table, select, filters) {
    if (!window.sb) return { rows: [], error: new Error("Supabase client is not available") };
    var query = window.sb.from(table).select(select || "*");
    Object.keys(filters || {}).forEach(function (key) {
      if (filters[key] != null) query = query.eq(key, filters[key]);
    });
    var result = await query;
    return { rows: result.data || [], error: result.error || null };
  }

  async function updateRow(table, patch, match) {
    if (!window.sb) return { ok: false, error: new Error("Supabase client is not available") };
    var query = window.sb.from(table).update(patch);
    Object.keys(match || {}).forEach(function (key) { query = query.eq(key, match[key]); });
    var result = await query.select();
    return { ok: !result.error && !!(result.data && result.data.length), rows: result.data || [], error: result.error || null };
  }

  async function insertRow(table, row) {
    if (!window.sb) return { ok: false, error: new Error("Supabase client is not available") };
    var result = await window.sb.from(table).insert(row).select();
    return { ok: !result.error && !!(result.data && result.data.length), row: result.data && result.data[0], error: result.error || null };
  }

  async function callRpc(name, args) {
    if (!window.sb) return { ok: false, error: new Error("Supabase client is not available") };
    var result = await window.sb.rpc(name, args || {});
    return { ok: !result.error, data: result.data, error: result.error || null };
  }

  async function deleteRow(table, match) {
    if (!window.sb) return { ok: false, error: new Error("Supabase client is not available") };
    var query = window.sb.from(table).delete();
    Object.keys(match || {}).forEach(function (key) { query = query.eq(key, match[key]); });
    var result = await query.select();
    return { ok: !result.error && !!(result.data && result.data.length), rows: result.data || [], error: result.error || null };
  }

  async function uploadImage(bucket, folder, file) {
    if (!window.sb) return { ok: false, error: new Error("Supabase client is not available") };
    var safe = String(file.name || "image").replace(/[^a-zA-Z0-9._-]/g, "_");
    var path = folder + "/" + Date.now() + "-" + safe;
    var result = await window.sb.storage.from(bucket).upload(path, file, {
      contentType: file.type,
      upsert: false
    });
    if (result.error) return { ok: false, error: result.error };
    var publicUrl = window.sb.storage.from(bucket).getPublicUrl(path);
    return { ok: true, path: path, url: publicUrl.data && publicUrl.data.publicUrl };
  }

  async function removeImage(bucket, path) {
    if (!window.sb || !path) return { ok: false };
    var result = await window.sb.storage.from(bucket).remove([path]);
    return { ok: !result.error, error: result.error || null };
  }

  /* A SECURITY DEFINER RPC exposes only id / name / email of user ids,
     so role desks can label records without reading the whole users table. */
  async function directory(ids) {
    var unique = [];
    (ids || []).forEach(function (id) {
      if (id && unique.indexOf(String(id)) === -1) unique.push(String(id));
    });
    if (!unique.length || !window.sb) return {};
    var result = await window.sb.rpc("wafra_user_directory", { ids: unique });
    if (result.error) {
      console.warn("WafraAdmin user directory:", result.error.message);
      return {};
    }
    var map = {};
    (result.data || []).forEach(function (row) { map[String(row.id)] = row; });
    return map;
  }

  /* -------------------------------------------------------------------
     Shared header / footer markup
     ------------------------------------------------------------------- */

  var headerHTML = [
    '<header class="navbar">',
    '  <div class="navbar-inner">',
    '    <a href="index.html" class="brand-logo" aria-label="Wafra Home"><img src="assets/images/header-logo.webp" alt="Wafra Logo"></a>',
    '    <nav class="desktop-nav" aria-label="Primary navigation">',
    '      <a href="index.html" class="nav-link">Home</a>',
    '      <a href="about.html" class="nav-link">About</a>',
    '      <a href="explore-meals.html" class="nav-link">Explore Meals</a>',
    '      <a href="donation.html" class="nav-link">Donate</a>',
    '      <a href="admin.html" class="nav-link" data-role-link="admin">Admin</a>',
    '      <a href="business-admin.html" class="nav-link" data-role-link="partner">Business Desk</a>',
    '      <a href="charity.html" class="nav-link" data-role-link="charity">Charity Desk</a>',
    '      <a href="contact.html" class="nav-link">Contact</a>',
    '    </nav>',
    '    <div class="nav-actions">',
    '      <button class="search-button" id="search-toggle" type="button" aria-label="Open search" aria-expanded="false">',
    '        <svg width="21" height="21" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><circle cx="11" cy="11" r="8"></circle><path d="m21 21-4.3-4.3"></path></svg>',
    '      </button>',
    '      <span class="profile-chip" id="profile-chip">',
    '        <span class="avatar" id="chip-avatar">W</span><span id="chip-name">Not signed in</span>',
    '      </span>',
    '      <a href="login.html" class="auth-button" id="auth-signin">Sign in</a>',
    '      <button class="auth-button solid hidden" id="auth-signout" type="button">Sign out</button>',
    '      <button class="mobile-menu-button" id="mobile-menu-button" type="button" aria-label="Open menu" aria-expanded="false"><span id="menu-symbol">☰</span></button>',
    '    </div>',
    '  </div>',
    '  <div class="search-drawer" id="search-drawer">',
    '    <form class="search-form" id="search-form">',
    '      <input type="search" id="search-input" placeholder="Search for meals, bakeries and food..." aria-label="Search meals and food">',
    '      <button type="submit">Find</button>',
    '    </form>',
    '  </div>',
    '  <nav class="mobile-nav" id="mobile-nav" aria-label="Mobile navigation">',
    '    <a href="index.html">Home</a><a href="about.html">About</a><a href="explore-meals.html">Explore Meals</a><a href="donation.html">Donate</a>',
    '    <a href="admin.html" data-role-link="admin">Admin</a>',
    '    <a href="business-admin.html" data-role-link="partner">Business Desk</a>',
    '    <a href="charity.html" data-role-link="charity">Charity Desk</a>',
    '    <a href="contact.html">Contact</a>',
    '  </nav>',
    '</header>'
  ].join("\n");

  var footerHTML = [
    '<footer class="wf-footer" id="contact">',
    '  <div class="wf-footer-inner">',
    '    <div class="wf-brand"><a href="index.html" aria-label="Wafra home"><img class="wf-logo" src="assets/images/footer.webp" alt="Wafra"></a></div>',
    '    <div class="wf-col"><h5>Quick links</h5><a href="about.html">About Wafra</a><a href="index.html#how-it-works">How it works</a><a href="explore-meals.html">Explore meals</a><a href="donation.html">Donate</a></div>',
    '    <div class="wf-col"><h5>Dashboards</h5><a href="admin.html" data-role-link="admin">Website admin</a><a href="business-admin.html" data-role-link="partner">Business desk</a><a href="charity.html" data-role-link="charity">Charity desk</a><a href="account.html">My account</a></div>',
    '    <div class="wf-col"><h5>For businesses</h5><a href="business.html">Join Wafra</a><a href="business_signup.html">Partner signup</a><a href="contact.html">Contact us</a></div>',
    '    <div class="wf-col"><h5>Follow Us</h5><a class="wf-social" href="https://facebook.com/" target="_blank" rel="noopener" aria-label="Facebook"><svg width="22" height="22" viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M24 12.07C24 5.4 18.63 0 12 0S0 5.4 0 12.07C0 18.1 4.39 23.1 10.13 24v-8.44H7.08v-3.49h3.05V9.41c0-3.02 1.79-4.69 4.53-4.69 1.31 0 2.68.24 2.68.24v2.97h-1.51c-1.49 0-1.96.93-1.96 1.88v2.26h3.33l-.53 3.49h-2.8V24C19.61 23.1 24 18.1 24 12.07z"/></svg></a></div>',
    '  </div>',
    '  <div class="wf-copyright">© 2026 Wafra. All rights reserved.</div>',
    '</footer>'
  ].join("\n");

  function mountChrome() {
    var header = document.getElementById("site-header");
    var footer = document.getElementById("site-footer");
    if (header && !header.firstElementChild) header.innerHTML = headerHTML;
    if (footer && !footer.firstElementChild) footer.innerHTML = footerHTML;

    var menuButton = document.getElementById("mobile-menu-button");
    var mobileNav = document.getElementById("mobile-nav");
    var menuSymbol = document.getElementById("menu-symbol");

    if (menuButton && mobileNav && menuSymbol) {
      function closeMenu() {
        mobileNav.classList.remove("open");
        menuButton.setAttribute("aria-expanded", "false");
        menuSymbol.textContent = "☰";
      }
      menuButton.addEventListener("click", function () {
        var open = mobileNav.classList.toggle("open");
        menuButton.setAttribute("aria-expanded", String(open));
        menuSymbol.textContent = open ? "×" : "☰";
      });
      mobileNav.querySelectorAll("a").forEach(function (link) { link.addEventListener("click", closeMenu); });
      window.addEventListener("resize", function () { if (window.innerWidth > 900) closeMenu(); });
    }

    var searchToggle = document.getElementById("search-toggle");
    var searchDrawer = document.getElementById("search-drawer");
    var searchForm = document.getElementById("search-form");
    var searchInput = document.getElementById("search-input");
    if (searchToggle && searchDrawer && searchForm && searchInput) {
      var closeBtn = document.createElement("button");
      closeBtn.type = "button";
      closeBtn.className = "search-close";
      closeBtn.setAttribute("aria-label", "Close search");
      closeBtn.textContent = "×";
      searchForm.appendChild(closeBtn);

      function closeSearch() {
        searchDrawer.style.display = "none";
        searchToggle.setAttribute("aria-expanded", "false");
        searchInput.value = "";
      }
      searchToggle.addEventListener("click", function () {
        var open = searchDrawer.style.display !== "block";
        searchDrawer.style.display = open ? "block" : "none";
        searchToggle.setAttribute("aria-expanded", String(open));
        if (open) searchInput.focus();
      });
      closeBtn.addEventListener("click", closeSearch);
      document.addEventListener("keydown", function (event) {
        if (event.key === "Escape" && searchDrawer.style.display === "block") closeSearch();
      });
      searchForm.addEventListener("submit", function (event) {
        event.preventDefault();
        var q = searchInput.value.trim();
        if (!q) return;
        window.location.href = "explore-meals.html?search=" + encodeURIComponent(q);
      });
    }

    var signout = document.getElementById("auth-signout");
    if (signout) {
      signout.addEventListener("click", function () {
        if (window.wafraSignOut) window.wafraSignOut("login.html");
        else window.location.href = "login.html";
      });
    }
  }

  function applyVisibility() {
    document.querySelectorAll("[data-role-link]").forEach(function (el) {
      var allowed = state.live && (state.role === "admin" || state.role === el.getAttribute("data-role-link"));
      el.hidden = !allowed;
    });
    var chip = document.getElementById("chip-avatar");
    var chipName = document.getElementById("chip-name");
    var signin = document.getElementById("auth-signin");
    var signout = document.getElementById("auth-signout");
    var label = state.profile ? (state.profile.name || state.profile.email || "Signed in") : "Not signed in";
    if (chipName) chipName.textContent = label;
    if (chip) chip.textContent = initials(label);
    if (signin) signin.classList.toggle("hidden", !!state.profile);
    if (signout) signout.classList.toggle("hidden", !state.profile);
  }

  function hideContent() {
    var content = document.querySelector(".dash-content");
    if (content) content.hidden = true;
  }

  function showBanner(requiredRoles) {
    var banner = document.getElementById("mode-banner");
    if (!banner) return;
    banner.hidden = false;
    banner.className = "mode-banner";

    if (state.reason === "unavailable") {
      banner.classList.add("blocked");
      banner.innerHTML = "<strong>Supabase unavailable.</strong> The site could not load the Supabase client. Refresh the page or check your connection.";
      hideContent();
      return;
    }

    if (state.reason === "signedout") {
      banner.classList.add("blocked");
      banner.innerHTML = '<strong>Sign in required.</strong> This workspace loads live records from Supabase. <a href="login.html" style="text-decoration:underline"><u>Sign in</u></a> with the correct role to continue.';
      hideContent();
      return;
    }

    if (state.blocked) {
      banner.classList.add("blocked");
      banner.innerHTML = "<strong>Access restricted.</strong> This workspace is for " +
        requiredRoles.map(function (r) { return ROLE_LABELS[r] || r; }).join(" / ") +
        " accounts. You are signed in as " + esc(ROLE_LABELS[state.role] || state.role || "another role") +
        '. <a href="account.html" style="text-decoration:underline"><u>Back to account</u></a>.';
      hideContent();
      return;
    }

    if (state.live) {
      banner.classList.add("live");
      banner.innerHTML = "<strong>Live Supabase session.</strong> Showing records authorised for " +
        esc(ROLE_LABELS[state.role] || state.role) + ". Changes are written directly to the database.";
    }
  }

  async function init(requiredRoles) {
    requiredRoles = requiredRoles || [];
    state.profile = null;
    state.role = "";
    state.live = false;
    state.blocked = false;
    state.reason = "";

    if (!window.sb) {
      state.reason = "unavailable";
    } else if (window.getWafraUserProfile) {
      try {
        var profile = await window.getWafraUserProfile();
        if (!profile) {
          state.reason = "signedout";
        } else {
          state.profile = profile;
          state.role = String(profile.role || "").toLowerCase();
          if (requiredRoles.length && requiredRoles.indexOf(state.role) === -1 && state.role !== "admin") {
            state.blocked = true;
          } else {
            state.live = true;
          }
        }
      } catch (error) {
        console.warn("WafraAdmin profile lookup failed:", error);
        state.reason = "signedout";
      }
    } else {
      state.reason = "unavailable";
    }

    applyVisibility();

    if (state.reason === "signedout") {
      hideContent();
      var currentPage = window.location.pathname.split("/").pop() + window.location.search;
      window.location.replace("login.html?next=" + encodeURIComponent(currentPage));
      return state;
    }

    showBanner(requiredRoles);
    return state;
  }

  function setKpis(items) {
    var grid = document.getElementById("kpi-grid");
    if (!grid) return;
    grid.innerHTML = items.map(function (item) {
      return '<article class="kpi-card' + (item.accent ? " accent" : "") + '">' +
        '<span class="kpi-label">' + esc(item.label) + "</span>" +
        '<span class="kpi-value">' + esc(item.value) + "</span>" +
        '<span class="kpi-note">' + esc(item.note || "") + "</span>" +
        "</article>";
    }).join("");
  }

  function renderActivity(items) {
    var box = document.getElementById("activity-list");
    if (!box) return;
    var rows = (items || []).slice().sort(function (a, b) {
      return new Date(b.at || 0).getTime() - new Date(a.at || 0).getTime();
    }).slice(0, 6);
    box.innerHTML = rows.length ? rows.map(function (row) {
      return '<div class="activity-item"><span class="dot"></span><div><b>' + esc(row.text) +
        "</b><small>" + esc(timeAgo(row.at)) + "</small></div></div>";
    }).join("") : '<div class="empty">No recent activity yet.</div>';
  }

  mountChrome();

  window.WafraAdmin = {
    state: state,
    init: init,
    esc: esc,
    money: money,
    dateLabel: dateLabel,
    timeAgo: timeAgo,
    badge: badge,
    initials: initials,
    toast: toast,
    reportError: reportError,
    emptyRow: emptyRow,
    asList: asList,
    fetchRows: fetchRows,
    updateRow: updateRow,
    insertRow: insertRow,
    callRpc: callRpc,
    deleteRow: deleteRow,
    uploadImage: uploadImage,
    removeImage: removeImage,
    directory: directory,
    setKpis: setKpis,
    renderActivity: renderActivity,
    isLive: function () { return state.live; },
    roleLabel: function (role) { return ROLE_LABELS[role] || role || "—"; }
  };
})();
