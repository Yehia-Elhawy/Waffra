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

  window.WafraPublicMenu = {
    fetchItems: fetchItems,
    fetchPartners: fetchPartners,
    escapeHtml: escapeHtml,
    priceLabel: priceLabel
  };
})();
