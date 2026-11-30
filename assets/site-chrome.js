/* =====================================================================
   WAFRA (وفرة) — SHARED HEADER + FOOTER  (assets/site-chrome.js)

   One header and one footer for every page.
   - Marks the current page (bold + underline).
   - Logged out: Login + Sign Up.
   - Logged in: cart icon, account icon (menu with account details and
     sign out) and, for business / charity / admin accounts, a
     Dashboard button.

   Use on every page:
     <link rel="stylesheet" href="assets/site-chrome.css">
     <div id="site-header"></div>          (optional, top of <body>)
     <script src="assets/site-chrome.js"></script>
     <div id="site-footer"></div>          (optional, end of <body>)
   If a placeholder is missing, the header goes to the top of <body>
   and the footer to the end of <body>.

   Needs window.sb (supabaseClient.js) only for the logged-in view.
   Read-only: it never creates or changes a user profile.
   ===================================================================== */

(function () {
  "use strict";

  if (window.WafraChrome) return;

  /* -------------------------------------------------------------------
     Settings
     ------------------------------------------------------------------- */

  var CONFIG = {
    supabaseRef: "jejpxpvqtxfxbwvhkmsz",   // used only to detect a saved session
    cacheKey: "wfx_nav_cache",
    // Where the cart is kept in localStorage. Keep the key your
    // explore-meals / checkout pages use FIRST in this list.
    cartKeys: ["wafra_cart", "wafraCart", "wafra-cart", "cart"]
  };

  var ROLE_LABEL = {
    customer: "Customer",
    partner: "Business",
    charity: "Charity",
    admin: "Website admin"
  };

  var ICON = {
    search: '<svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="11" cy="11" r="8"/><path d="m21 21-4.3-4.3"/></svg>',
    cart: '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M3 4h2.2l2.1 10.2a1.5 1.5 0 0 0 1.5 1.2h8.2a1.5 1.5 0 0 0 1.5-1.1L20 8H6.2"/><circle cx="9.5" cy="19.5" r="1.3"/><circle cx="17" cy="19.5" r="1.3"/></svg>',
    user: '<svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="12" cy="8" r="4"/><path d="M4 20c0-4 3.6-6.5 8-6.5s8 2.5 8 6.5"/></svg>',
    dash: '<svg viewBox="0 0 24 24" aria-hidden="true"><rect x="3" y="3" width="7" height="9" rx="1.5"/><rect x="14" y="3" width="7" height="5" rx="1.5"/><rect x="14" y="12" width="7" height="9" rx="1.5"/><rect x="3" y="16" width="7" height="5" rx="1.5"/></svg>',
    out: '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M9 21H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h4"/><path d="m16 17 5-5-5-5"/><path d="M21 12H9"/></svg>',
    close: '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M18 6 6 18"/><path d="m6 6 12 12"/></svg>'
  };

  /* -------------------------------------------------------------------
     Which page is open?
     ------------------------------------------------------------------- */

  function currentPage() {
    var file = (window.location.pathname.split("/").pop() || "").toLowerCase();
    if (file === "" || file === "index.html") file = "index.html";
    var params = new URLSearchParams(window.location.search);
    return { file: file, category: (params.get("category") || "").toLowerCase() };
  }

  function activeNavKey(page) {
    var f = page.file;
    if (f === "index.html") return "home";
    if (f === "explore-meals.html") return page.category === "surplus" ? "surplus" : "explore";
    if (f === "donation.html") return "donate";
    if (f === "business.html" || f === "business_signup.html" || f === "business-support.html" || f === "business-pending.html") return "business";
    if (f === "contact.html") return "contact";
    return "";
  }

  var DASHBOARD_FILES = ["admin.html", "business-admin.html", "charity.html", "business-pending.html"];

  /* -------------------------------------------------------------------
     Markup (no user data in here; names and emails are added later
     with textContent)
     ------------------------------------------------------------------- */

  var NAV = [
    { key: "home", label: "Home", href: "index.html" },
    { key: "explore", label: "Explore Meals", href: "explore-meals.html" },
    { key: "surplus", label: "Surplus Deals", href: "explore-meals.html?category=surplus" },
    { key: "donate", label: "Donate", href: "donation.html" },
    { key: "business", label: "For Businesses", href: "business.html" },
    { key: "contact", label: "Contact", href: "contact.html" }
  ];

  function headerHTML() {
    var links = NAV.map(function (n) {
      return '<a class="wfx-link" data-key="' + n.key + '" data-label="' + n.label + '" href="' + n.href + '">' + n.label + "</a>";
    }).join("");

    var mobileLinks = NAV.map(function (n) {
      return '<a data-key="' + n.key + '" href="' + n.href + '">' + n.label + "</a>";
    }).join("");

    return [
      '<div class="wfx-bar">',
      '  <a class="wfx-brand" href="index.html" aria-label="Wafra home"><img src="assets/images/header-logo.webp" alt="Wafra" width="1024" height="159"></a>',
      '  <nav class="wfx-nav" aria-label="Primary navigation">' + links + "</nav>",
      '  <div class="wfx-actions">',
      '    <button class="wfx-icon-btn" id="wfx-search-toggle" type="button" aria-label="Open search" aria-expanded="false">' + ICON.search + "</button>",
      '    <a class="wfx-icon-btn" id="wfx-cart" href="checkout.html" aria-label="Cart" hidden>' + ICON.cart + '<span class="wfx-cart-count" id="wfx-cart-count" hidden>0</span></a>',
      '    <a class="wfx-pill" id="wfx-login" href="login.html">Login</a>',
      '    <a class="wfx-pill wfx-solid" id="wfx-signup" href="signup-choice.html">Sign Up</a>',
      '    <a class="wfx-pill wfx-solid" id="wfx-dash" href="#" hidden>' + ICON.dash + "<span>Dashboard</span></a>",
      '    <div class="wfx-account" id="wfx-account" hidden>',
      '      <button class="wfx-icon-btn" id="wfx-user-btn" type="button" aria-label="Account menu" aria-haspopup="menu" aria-expanded="false" aria-controls="wfx-menu">' + ICON.user + "</button>",
      '      <div class="wfx-menu" id="wfx-menu" role="menu" hidden>',
      '        <div class="wfx-menu-head"><p class="wfx-menu-name" id="wfx-name"></p><p class="wfx-menu-email" id="wfx-email"></p><span class="wfx-role" id="wfx-role"></span></div>',
      '        <a class="wfx-menu-item" id="wfx-menu-account" role="menuitem" href="account.html">' + ICON.user + "<span>Account details</span></a>",
      '        <a class="wfx-menu-item" id="wfx-menu-dash" role="menuitem" href="#" hidden>' + ICON.dash + "<span>Dashboard</span></a>",
      '        <a class="wfx-menu-item" id="wfx-menu-business" role="menuitem" href="business-admin.html" hidden>' + ICON.dash + "<span>Business desk</span></a>",
      '        <a class="wfx-menu-item" id="wfx-menu-charity" role="menuitem" href="charity.html" hidden>' + ICON.dash + "<span>Charity desk</span></a>",
      '        <div class="wfx-menu-sep"></div>',
      '        <button class="wfx-menu-item" id="wfx-signout" type="button" role="menuitem">' + ICON.out + "<span>Sign out</span></button>",
      "      </div>",
      "    </div>",
      '    <button class="wfx-icon-btn wfx-burger" id="wfx-burger" type="button" aria-label="Open menu" aria-expanded="false"><span id="wfx-burger-symbol" aria-hidden="true">☰</span></button>',
      "  </div>",
      "</div>",
      '<div class="wfx-search" id="wfx-search">',
      '  <form class="wfx-search-form" id="wfx-search-form">',
      '    <input type="search" id="wfx-search-input" placeholder="Search for meals, bakeries and food..." aria-label="Search meals and food">',
      '    <button type="submit" class="wfx-search-go">Find</button>',
      '    <button type="button" class="wfx-search-close" id="wfx-search-close" aria-label="Close search">' + ICON.close + "</button>",
      "  </form>",
      "</div>",
      '<nav class="wfx-mobile" id="wfx-mobile" aria-label="Mobile navigation">',
      mobileLinks,
      '  <div class="wfx-mobile-group" id="wfx-mobile-out">',
      '    <div class="wfx-mobile-auth"><a href="login.html">Login</a><a href="signup-choice.html">Sign Up</a></div>',
      "  </div>",
      '  <div class="wfx-mobile-group" id="wfx-mobile-in" hidden>',
      '    <a id="wfx-mobile-dash" href="#" hidden>Dashboard</a>',
      '    <a id="wfx-mobile-business" href="business-admin.html" hidden>Business desk</a>',
      '    <a id="wfx-mobile-charity" href="charity.html" hidden>Charity desk</a>',
      '    <a id="wfx-mobile-account" href="account.html">Account details</a>',
      '    <a id="wfx-mobile-cart" href="checkout.html">Cart</a>',
      '    <button id="wfx-mobile-signout" type="button">Sign out</button>',
      "  </div>",
      "</nav>"
    ].join("\n");
  }

  var FACEBOOK = '<svg width="22" height="22" viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M24 12.07C24 5.4 18.63 0 12 0S0 5.4 0 12.07C0 18.1 4.39 23.1 10.13 24v-8.44H7.08v-3.49h3.05V9.41c0-3.02 1.79-4.69 4.53-4.69 1.31 0 2.68.24 2.68.24v2.97h-1.51c-1.49 0-1.96.93-1.96 1.88v2.26h3.33l-.53 3.49h-2.8V24C19.61 23.1 24 18.1 24 12.07z"/></svg>';

  function footerHTML() {
    return [
      '<div class="wfx-footer-inner">',
      '  <div class="wfx-brand-col"><a href="index.html" aria-label="Wafra home"><img class="wfx-footer-logo" src="assets/images/footer.webp" alt="Wafra" width="1024" height="154" loading="lazy"></a></div>',
      '  <div class="wfx-col"><h5>Quick links</h5><a href="about.html">About Wafra</a><a href="index.html#how-it-works">How it works</a><a href="explore-meals.html">Explore meals</a><a href="donation.html">Donate</a></div>',
      '  <div class="wfx-col"><h5>For businesses</h5><a href="business_signup.html">Join Wafra</a><a href="business-support.html">Business support</a><a href="faqs.html">FAQs</a><a href="contact.html">Contact us</a></div>',
      '  <div class="wfx-col"><h5>Legal</h5><a href="privacy.html">Privacy policy</a><a href="terms.html">Terms and conditions</a></div>',
      '  <div class="wfx-col"><h5>Follow Us</h5><a class="wfx-social" href="#" aria-label="Facebook">' + FACEBOOK + "</a></div>",
      "</div>"
    ].join("\n");
  }

  /* -------------------------------------------------------------------
     Mount
     ------------------------------------------------------------------- */

  var els = {};

  function ensureFont() {
    if (document.querySelector('link[href*="DM+Sans"]')) return;
    var pre = document.createElement("link");
    pre.rel = "stylesheet";
    pre.href = "https://fonts.googleapis.com/css2?family=DM+Sans:wght@400;500;600;700&display=swap";
    document.head.appendChild(pre);
  }

  function mountHeader() {
    ensureFont();

    var header = document.createElement("header");
    header.className = "wfx-header";
    header.id = "wfx-header";
    header.innerHTML = headerHTML();

    var headerHost = document.getElementById("site-header");
    if (headerHost) headerHost.replaceWith(header);
    else document.body.insertBefore(header, document.body.firstChild);

    [
      "search-toggle", "search", "search-form", "search-input", "search-close",
      "cart", "cart-count", "login", "signup", "dash", "account", "user-btn", "menu",
      "name", "email", "role", "menu-account", "menu-dash", "signout",
      "burger", "burger-symbol", "mobile", "mobile-out", "mobile-in",
      "mobile-dash", "mobile-account", "mobile-cart", "mobile-signout",
      "menu-business", "menu-charity", "mobile-business", "mobile-charity"
    ].forEach(function (id) { els[id] = document.getElementById("wfx-" + id); });
  }

  function mountFooter() {
    if (document.getElementById("wfx-footer")) return;
    var footer = document.createElement("footer");
    footer.className = "wfx-footer";
    footer.id = "wfx-footer";
    footer.innerHTML = footerHTML();

    var footerHost = document.getElementById("site-footer");
    if (footerHost) footerHost.replaceWith(footer);
    else document.body.appendChild(footer);
  }

  /* -------------------------------------------------------------------
     Current page: bold + underline
     ------------------------------------------------------------------- */

  function markCurrentPage() {
    var page = currentPage();
    var key = activeNavKey(page);

    header().querySelectorAll(".wfx-link, .wfx-mobile a[data-key]").forEach(function (link) {
      if (key && link.getAttribute("data-key") === key) link.setAttribute("aria-current", "page");
      else link.removeAttribute("aria-current");
    });

    if (page.file === "account.html") {
      els["user-btn"].setAttribute("aria-current", "page");
      els["menu-account"].setAttribute("aria-current", "page");
      els["mobile-account"].setAttribute("aria-current", "page");
    }
    if (page.file === "checkout.html" || page.file === "payment.html" || page.file === "card-payment.html") {
      els.cart.setAttribute("aria-current", "page");
      els["mobile-cart"].setAttribute("aria-current", "page");
    }
    [["business-admin.html", els["menu-business"], els["mobile-business"]], ["charity.html", els["menu-charity"], els["mobile-charity"]]].forEach(function (d) {
      [d[1], d[2]].forEach(function (el) {
        if (page.file === d[0]) el.setAttribute("aria-current", "page");
        else el.removeAttribute("aria-current");
      });
    });

    if (DASHBOARD_FILES.indexOf(page.file) !== -1) {
      [els.dash, els["menu-dash"], els["mobile-dash"]].forEach(function (el) {
        // only the button that points to this page
        if ((el.getAttribute("href") || "").toLowerCase() === page.file || page.file === "business-pending.html") {
          el.setAttribute("aria-current", "page");
        } else {
          el.removeAttribute("aria-current");
        }
      });
    }
  }

  function header() { return document.getElementById("wfx-header"); }

  /* -------------------------------------------------------------------
     Menus: burger, search, account dropdown
     ------------------------------------------------------------------- */

  function closeMobile() {
    els.mobile.classList.remove("open");
    els.burger.setAttribute("aria-expanded", "false");
    els["burger-symbol"].textContent = "☰";
  }

  function closeSearch() {
    els.search.classList.remove("open");
    els["search-toggle"].setAttribute("aria-expanded", "false");
    els["search-input"].value = "";
  }

  function closeAccount(returnFocus) {
    if (els.menu.hidden) return;
    els.menu.hidden = true;
    els["user-btn"].setAttribute("aria-expanded", "false");
    if (returnFocus) els["user-btn"].focus();
  }

  function wireMenus() {

    els.burger.addEventListener("click", function () {
      var open = els.mobile.classList.toggle("open");
      els.burger.setAttribute("aria-expanded", String(open));
      els["burger-symbol"].textContent = open ? "×" : "☰";
    });

    els.mobile.querySelectorAll("a").forEach(function (a) { a.addEventListener("click", closeMobile); });

    window.addEventListener("resize", function () {
      if (window.innerWidth > 1000) closeMobile();
    });

    els["search-toggle"].addEventListener("click", function () {
      var open = !els.search.classList.contains("open");
      els.search.classList.toggle("open", open);
      els["search-toggle"].setAttribute("aria-expanded", String(open));
      if (open) els["search-input"].focus();
      else els["search-input"].value = "";
    });

    els["search-close"].addEventListener("click", closeSearch);

    els["search-form"].addEventListener("submit", function (event) {
      event.preventDefault();
      var value = els["search-input"].value.trim();
      if (value) window.location.href = "explore-meals.html?search=" + encodeURIComponent(value);
    });

    els["user-btn"].addEventListener("click", function (event) {
      event.stopPropagation();
      var open = els.menu.hidden;
      els.menu.hidden = !open;
      els["user-btn"].setAttribute("aria-expanded", String(open));
      if (open) {
        var first = els.menu.querySelector("a:not([hidden]), button");
        if (first) first.focus();
      }
    });

    document.addEventListener("click", function (event) {
      if (!els.menu.hidden && !els.account.contains(event.target)) closeAccount(false);
    });

    document.addEventListener("keydown", function (event) {
      if (event.key !== "Escape") return;
      if (!els.menu.hidden) closeAccount(true);
      if (els.search.classList.contains("open")) closeSearch();
      if (els.mobile.classList.contains("open")) closeMobile();
    });

    function signOut() {
      clearCache();
      if (window.wafraSignOut) window.wafraSignOut("login.html");
      else window.location.href = "login.html";
    }

    els.signout.addEventListener("click", signOut);
    els["mobile-signout"].addEventListener("click", signOut);
  }

  /* -------------------------------------------------------------------
     Logged in / logged out
     state = null, or { name, email, role, dash }
     ------------------------------------------------------------------- */

  function applyState(state) {
    var signedIn = !!state;

    els.login.hidden = signedIn;
    els.signup.hidden = signedIn;
    els["mobile-out"].hidden = signedIn;

    els.cart.hidden = !signedIn;
    els.account.hidden = !signedIn;
    els["mobile-in"].hidden = !signedIn;

    var dash = signedIn && state.dash ? state.dash : "";

    [els.dash, els["menu-dash"], els["mobile-dash"]].forEach(function (el) {
      el.hidden = !dash;
      if (dash) el.setAttribute("href", dash);
    });

    // The website admin can open every desk
    var isAdmin = signedIn && state.role === "admin";
    [els["menu-business"], els["menu-charity"], els["mobile-business"], els["mobile-charity"]].forEach(function (el) {
      el.hidden = !isAdmin;
    });

    if (!signedIn) {
      closeAccount(false);
      return;
    }

    els.name.textContent = state.name || "My account";
    els.email.textContent = state.email || "";
    els.email.hidden = !state.email;
    els.role.textContent = ROLE_LABEL[state.role] || "Customer";
    els["user-btn"].setAttribute("aria-label", "Account menu, " + (state.name || "signed in"));
  }

  function dashboardFor(role, partnerVerified) {
    if (role === "admin") return "admin.html";
    if (role === "charity") return "charity.html";
    if (role === "partner") return partnerVerified === false ? "business-pending.html" : "business-admin.html";
    return "";
  }

  /* A saved Supabase session exists in this browser */
  function hasSavedSession() {
    try {
      var exact = "sb-" + CONFIG.supabaseRef + "-auth-token";
      if (window.localStorage.getItem(exact)) return true;
      for (var i = 0; i < window.localStorage.length; i++) {
        var k = window.localStorage.key(i) || "";
        if (k.indexOf("sb-") === 0 && /-auth-token$/.test(k)) return true;
      }
    } catch (e) {}
    return false;
  }

  function readCache() {
    try {
      var raw = window.localStorage.getItem(CONFIG.cacheKey);
      return raw ? JSON.parse(raw) : null;
    } catch (e) { return null; }
  }

  function writeCache(state) {
    try {
      // Only what is needed to draw the header before the check finishes.
      // No email is stored.
      window.localStorage.setItem(CONFIG.cacheKey, JSON.stringify({
        uid: state.uid, name: state.name, role: state.role, dash: state.dash
      }));
    } catch (e) {}
  }

  function clearCache() {
    try { window.localStorage.removeItem(CONFIG.cacheKey); } catch (e) {}
  }

  /* Draw the logged-in header at once from the saved hint, then verify */
  function optimisticRender() {
    var cache = readCache();
    if (cache && hasSavedSession()) {
      applyState({ name: cache.name, email: "", role: cache.role, dash: cache.dash });
    } else {
      applyState(null);
    }
  }

  var refreshing = false;

  async function refreshAuth() {
    if (refreshing || !window.sb) return;
    refreshing = true;
    try {
      var sessionResult = await window.sb.auth.getSession();
      var session = sessionResult && sessionResult.data && sessionResult.data.session;

      if (!session || !session.user) {
        clearCache();
        applyState(null);
        return;
      }

      var user = session.user;
      var meta = user.user_metadata || {};
      var name = meta.full_name || meta.name || (user.email ? user.email.split("@")[0] : "My account");
      var role = "customer";

      // Read-only lookup. Never use getWafraUserProfile() here: it creates a
      // "customer" row when none exists and could break business onboarding.
      try {
        var res = await window.sb.from("users").select("name, email, role").eq("id", user.id).maybeSingle();
        if (res && res.data) {
          role = String(res.data.role || "customer").toLowerCase();
          name = res.data.name || name;
        }
      } catch (e) {}

      var verified = null;
      if (role === "partner") {
        try {
          var p = await window.sb.from("partners").select("is_verified").eq("user_id", user.id).maybeSingle();
          if (p && !p.error) verified = !!(p.data && p.data.is_verified);
        } catch (e) {}
      }

      var state = {
        uid: user.id,
        name: name,
        email: user.email || "",
        role: role,
        dash: dashboardFor(role, verified)
      };

      writeCache(state);
      applyState(state);
      markCurrentPage();

    } catch (error) {
      if (window.console) console.warn("Wafra header: could not check the session", error);
    } finally {
      refreshing = false;
    }
  }

  function whenSupabaseReady(callback) {
    if (window.sb) { callback(); return; }
    var tries = 0;
    var timer = window.setInterval(function () {
      tries++;
      if (window.sb) { window.clearInterval(timer); callback(); }
      else if (tries > 160) { window.clearInterval(timer); }   // gives up after ~8 s
    }, 50);
  }

  function initAuth() {
    whenSupabaseReady(function () {
      refreshAuth();
      window.sb.auth.onAuthStateChange(function (event) {
        if (event === "SIGNED_OUT") {
          clearCache();
          applyState(null);
        } else if (event === "SIGNED_IN" || event === "USER_UPDATED") {
          window.setTimeout(refreshAuth, 0);   // never call Supabase inside this callback
        }
      });
    });
  }

  /* -------------------------------------------------------------------
     Cart badge (localStorage)
     ------------------------------------------------------------------- */

  function countItems(value) {
    if (value == null) return 0;
    if (typeof value === "number") return value > 0 ? value : 0;
    if (Array.isArray(value)) {
      return value.reduce(function (sum, item) {
        if (item && typeof item === "object") {
          var q = Number(item.qty != null ? item.qty : item.quantity != null ? item.quantity : item.count != null ? item.count : 1);
          return sum + (q > 0 ? q : 1);
        }
        return sum + 1;
      }, 0);
    }
    if (typeof value === "object") {
      if (Array.isArray(value.items)) return countItems(value.items);
      return Object.keys(value).reduce(function (sum, k) { return sum + countItems(value[k]); }, 0);
    }
    return 0;
  }

  function readCartCount() {
    try {
      for (var i = 0; i < CONFIG.cartKeys.length; i++) {
        var raw = window.localStorage.getItem(CONFIG.cartKeys[i]);
        if (raw) return countItems(JSON.parse(raw));
      }
    } catch (e) {}
    return 0;
  }

  function refreshCart() {
    if (!els["cart-count"]) return;
    var n = readCartCount();
    els["cart-count"].textContent = n > 99 ? "99+" : String(n);
    els["cart-count"].hidden = n < 1;
    els.cart.setAttribute("aria-label", n > 0 ? "Cart, " + n + (n === 1 ? " item" : " items") : "Cart");
  }

  function initCart() {
    refreshCart();
    window.addEventListener("storage", refreshCart);
    window.addEventListener("wafra:cart-changed", refreshCart);
    document.addEventListener("visibilitychange", function () { if (!document.hidden) refreshCart(); });
    // Same-tab changes do not fire "storage", so check now and then.
    window.setInterval(function () { if (!document.hidden) refreshCart(); }, 1500);
  }

  /* -------------------------------------------------------------------
     Start
     ------------------------------------------------------------------- */

  function start() {
    mountHeader();
    if (document.readyState === "loading") {
      document.addEventListener("DOMContentLoaded", mountFooter);
    } else {
      mountFooter();
    }
    wireMenus();
    optimisticRender();
    markCurrentPage();
    initCart();
    initAuth();
  }

  window.WafraChrome = {
    refresh: refreshAuth,
    refreshCart: refreshCart,
    config: CONFIG
  };

  if (document.body) start();
  else document.addEventListener("DOMContentLoaded", start);

})();
