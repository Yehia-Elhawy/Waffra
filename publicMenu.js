// ═════════════════════════════════════════════════════════════════
// WAFRA (وفرة) — Public menu reader
// Reads live, available menu items uploaded by partners from
// Supabase through a public read-only RPC; anonymous visitors get
// no direct table access and never see private partner data.
// ═════════════════════════════════════════════════════════════════

(function () {
  "use strict";

  function escapeHtml(value) {
    return String(value == null ? "" : value).replace(/[&<>"']/g, function (c) {
      return { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c];
    });
  }

  function priceLabel(value) {
    var number = Number(value || 0);
    return "EGP " + (Number.isInteger(number) ? number : number.toFixed(2));
  }

  /* Returns a normalised list of live menu items. Never throws: a
     network/RLS problem simply yields an empty list so public pages
     keep their static content. */
  async function fetchItems() {
    if (!window.sb) return [];
    try {
      // The public feed is an anon-callable, SECURITY DEFINER function that
      // returns only available meals from verified partners. Anonymous users
      // get no direct table grants, so no private partner fields can leak.
      var result = await window.sb.rpc("wafra_public_menu");
      if (result.error) {
        console.warn("Wafra public menu:", result.error.message || result.error);
        return [];
      }
      return (result.data || []).map(function (row) {
        return {
          id: row.id,
          partnerId: row.partner_id,
          name: row.name || "Wafra meal",
          description: row.description || "",
          price: Number(row.price || 0),
          priceLabel: priceLabel(row.price),
          imageUrl: row.image_url || "",
          business: row.business_name ? row.business_name : "Wafra partner",
          city: row.city || "",
          verified: !!row.is_verified,
          stock: Number(row.stock_quantity || 0),
          isPro: !!row.is_pro
        };
      });
    } catch (error) {
      console.warn("Wafra public menu:", error);
      return [];
    }
  }

  async function fetchPartners() {
    if (!window.sb) return [];
    try {
      var result = await window.sb.rpc("wafra_public_partners");
      if (result.error) {
        console.warn("Wafra public partners:", result.error.message || result.error);
        return [];
      }
      return (result.data || []).map(function (row) {
        return {
          id: row.id,
          businessName: row.business_name || "Wafra Partner",
          businessType: row.business_type || "",
          businessCategory: row.business_category || "",
          city: row.city || "",
          logoUrl: row.logo_url || "",
          availableCount: Number(row.available_count || 0),
          isPro: !!row.is_pro
        };
      });
    } catch (error) {
      console.warn("Wafra public partners:", error);
      return [];
    }
  }

  /* Shared Meal Details modal (opens when a user clicks a meal card
     to view full un-truncated description and details) */
  var modalBackdrop = null;
  var modalActionCb = null;

  function ensureMealModal() {
    if (modalBackdrop) return modalBackdrop;
    var el = document.createElement("div");
    el.className = "wfx-meal-modal-backdrop";
    el.setAttribute("role", "dialog");
    el.setAttribute("aria-modal", "true");
    el.setAttribute("aria-labelledby", "wfx-meal-modal-title");
    el.innerHTML =
      '<div class="wfx-meal-modal">' +
        '<div class="wfx-meal-modal-media">' +
          '<span class="pro-badge-photo" id="wfx-meal-modal-pro" hidden>Pro</span>' +
          '<img id="wfx-meal-modal-img" src="" alt="">' +
          '<button type="button" class="wfx-meal-modal-close" id="wfx-meal-modal-close" aria-label="Close details">&times;</button>' +
        '</div>' +
        '<div class="wfx-meal-modal-body">' +
          '<h3 class="wfx-meal-modal-title" id="wfx-meal-modal-title"></h3>' +
          '<div class="wfx-meal-modal-from" id="wfx-meal-modal-from"></div>' +
          '<p class="wfx-meal-modal-price" id="wfx-meal-modal-price"></p>' +
          '<p class="wfx-meal-modal-desc" id="wfx-meal-modal-desc"></p>' +
        '</div>' +
        '<div class="wfx-meal-modal-foot">' +
          '<button type="button" class="wfx-meal-modal-action" id="wfx-meal-modal-action">Add to Cart</button>' +
        '</div>' +
      '</div>';

    document.body.appendChild(el);
    el.addEventListener("click", function (event) {
      if (event.target === el) closeMealModal();
    });
    el.querySelector("#wfx-meal-modal-close").addEventListener("click", closeMealModal);
    el.querySelector("#wfx-meal-modal-action").addEventListener("click", function () {
      var cb = modalActionCb;
      closeMealModal();
      if (typeof cb === "function") cb();
    });
    document.addEventListener("keydown", function (event) {
      if (event.key === "Escape" && modalBackdrop && modalBackdrop.classList.contains("open")) {
        closeMealModal();
      }
    });
    modalBackdrop = el;
    return el;
  }

  function closeMealModal() {
    if (!modalBackdrop) return;
    modalBackdrop.classList.remove("open");
    document.body.classList.remove("modal-open");
    modalActionCb = null;
  }

  function openMealModal(item, opts) {
    if (!item) return;
    var el = ensureMealModal();
    var options = opts || {};
    var photo = item.imageUrl || "assets/images/food-donation-home.webp";
    var fromText = item.city ? (item.business + " · " + item.city) : (item.business || "Wafra partner");
    var descText = String(item.description || "").trim() || ("Freshly prepared meal from " + (item.business || "Wafra partner") + ".");

    var imgEl = el.querySelector("#wfx-meal-modal-img");
    imgEl.src = photo;
    imgEl.alt = item.name || "Meal photo";
    el.querySelector("#wfx-meal-modal-pro").hidden = !item.isPro;
    el.querySelector("#wfx-meal-modal-title").textContent = item.name || "Wafra meal";

    var fromEl = el.querySelector("#wfx-meal-modal-from");
    fromEl.innerHTML = '<span>' + escapeHtml(fromText) + '</span>' +
      (item.isPro ? '<span class="pro-badge">Pro</span>' : '');

    el.querySelector("#wfx-meal-modal-price").textContent = item.priceLabel || priceLabel(item.price);
    el.querySelector("#wfx-meal-modal-desc").textContent = descText;

    var actionBtn = el.querySelector("#wfx-meal-modal-action");
    actionBtn.textContent = options.actionLabel || "Add to Cart";
    modalActionCb = typeof options.onAction === "function" ? options.onAction : null;
    actionBtn.hidden = !modalActionCb;

    el.classList.add("open");
    document.body.classList.add("modal-open");
    el.querySelector("#wfx-meal-modal-close").focus();
  }

  window.WafraPublicMenu = {
    fetchItems: fetchItems,
    fetchPartners: fetchPartners,
    escapeHtml: escapeHtml,
    priceLabel: priceLabel,
    openMealModal: openMealModal,
    closeMealModal: closeMealModal
  };
})();
