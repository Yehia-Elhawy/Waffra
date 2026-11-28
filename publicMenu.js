// ═════════════════════════════════════════════════════════════════
// WAFRA (وفرة) — Public menu reader
// Reads live, available menu items uploaded by partners from
// Supabase. Anonymous visitors can read these rows; RLS hides
// unavailable items and private partner data.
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
      var result = await window.sb
        .from("menu_items")
        .select("id,partner_id,name,description,price,image_url,stock_quantity,is_available,partners(business_name,city,is_verified)")
        .eq("is_available", true)
        .order("id", { ascending: false })
        .limit(24);
      if (result.error) {
        console.warn("Wafra public menu:", result.error.message || result.error);
        return [];
      }
      return (result.data || []).map(function (row) {
        // partner_id is unique, so PostgREST returns a to-one object.
        var partner = Array.isArray(row.partners) ? row.partners[0] : row.partners;
        return {
          id: row.id,
          name: row.name || "Wafra meal",
          description: row.description || "",
          price: Number(row.price || 0),
          priceLabel: priceLabel(row.price),
          imageUrl: row.image_url || "",
          business: partner && partner.business_name ? partner.business_name : "Wafra partner",
          city: partner && partner.city ? partner.city : "",
          verified: !!(partner && partner.is_verified),
          stock: Number(row.stock_quantity || 0)
        };
      });
    } catch (error) {
      console.warn("Wafra public menu:", error);
      return [];
    }
  }

  window.WafraPublicMenu = {
    fetchItems: fetchItems,
    escapeHtml: escapeHtml,
    priceLabel: priceLabel
  };
})();
