/* =====================================================================
   WAFRA (وفرة) — Live Supabase Checkout & Order Submission Helper
   Used by checkout.html, payment.html, and card-payment.html.
   - Reads live prices & availability from wafra_public_menu().
   - Never sends prices, totals, statuses, card numbers, or CVCs to the server;
     PostgreSQL triggers calculate unit_price, orders.total_amount, and
     payments.amount on the server and force status = 'pending'.
   ===================================================================== */

(function () {
  "use strict";

  function newIdempotencyKey() {
    if (window.crypto && typeof window.crypto.randomUUID === "function") {
      return window.crypto.randomUUID();
    }
    return "wfx_" + Date.now() + "_" + Math.random().toString(36).slice(2, 12);
  }

  function normKey(text) {
    return String(text || "").trim().toLowerCase().replace(/\s+/g, " ");
  }

  function extractMenuItemId(item) {
    if (!item) return null;
    if (item.menuItemId && Number.isFinite(Number(item.menuItemId))) {
      return Number(item.menuItemId);
    }
    var m = String(item.id || "").match(/^live-(\d+)$/);
    return m ? Number(m[1]) : null;
  }

  function friendlyOrderError(err) {
    var raw = String((err && (err.message || err.details)) || err || "");
    var low = raw.toLowerCase();
    if (low.includes("not taking orders right now")) {
      return "This business is not taking orders right now. Please remove its items from your cart or choose another business.";
    }
    if (low.includes("please sign in")) {
      return "Please sign in before placing an order.";
    }
    if (low.includes("row-level security") || low.includes("42501") || low.includes("customer account")) {
      return "Orders can only be placed using an active customer account. Please sign in as a customer.";
    }
    if (low.includes("menu item not found") || low.includes("no longer available")) {
      return "One or more meals in your cart are no longer available. Please remove them from your cart and try again.";
    }
    if (low.includes("does not belong to this order")) {
      return "Your cart items could not be matched to the business. Please refresh your cart at Checkout.";
    }
    if (low.includes("invalid total amount") || low.includes("has no items")) {
      return "Your order has no valid items. Please review your cart and try again.";
    }
    if (low.includes("failed to fetch") || low.includes("networkerror")) {
      return "Network error while saving your order. Please check your connection and try again.";
    }
    if (low.includes("verify live menu")) {
      return "We could not verify live menu availability right now. Please try again in a moment.";
    }
    return "We could not complete your order right now. Please review your cart and try again.";
  }

  /* Fetches live available items from Supabase and enriches cart items
     with canonical menuItemId, partnerId, live price, and availability. */
  async function hydrateItems(items) {
    var list = Array.isArray(items) ? items : [];
    if (!window.sb || !list.length) {
      return { items: list, unavailable: [], liveMap: {} };
    }

    var res = await window.sb.rpc("wafra_public_menu");
    if (res.error) {
      throw new Error("Could not verify live menu items right now.");
    }

    var rows = Array.isArray(res.data) ? res.data : [];
    var byId = {};
    var byNameBiz = {};
    var byName = {};

    rows.forEach(function (r) {
      byId[String(r.id)] = r;
      var n = normKey(r.name);
      var b = normKey(r.business_name);
      if (n && b) byNameBiz[n + "|" + b] = r;
      if (n && !byName[n]) byName[n] = r;
    });

    var unavailable = [];
    var hydrated = list.map(function (item) {
      var copy = Object.assign({}, item);
      var mid = extractMenuItemId(copy);
      var match = mid ? byId[String(mid)] : null;
      if (!match) {
        var bizPart = String(copy.from || copy.business || "").split("·")[0];
        match = byNameBiz[normKey(copy.name) + "|" + normKey(bizPart)] || byName[normKey(copy.name)] || null;
      }

      if (match) {
        copy.menuItemId = Number(match.id);
        copy.partnerId = Number(match.partner_id);
        copy.price = Number(match.price || 0);
        copy.city = match.city || copy.city || "";
        var labelFrom = match.city ? (match.business_name + " · " + match.city) : (match.business_name || copy.from || copy.business || "");
        if (copy.from !== undefined) copy.from = labelFrom;
        if (copy.business !== undefined) copy.business = labelFrom;
        if (match.image_url) {
          if (copy.img !== undefined) copy.img = match.image_url;
          if (copy.image !== undefined) copy.image = match.image_url;
        }
        copy.unavailable = false;
      } else {
        copy.unavailable = true;
        unavailable.push(copy);
      }
      return copy;
    });

    return { items: hydrated, unavailable: unavailable, liveMap: byId };
  }

  function groupByPartner(items) {
    var groups = {};
    var order = [];
    items.forEach(function (item) {
      var pid = Number(item.partnerId);
      if (!groups[pid]) {
        groups[pid] = { partnerId: pid, items: [] };
        order.push(groups[pid]);
      }
      groups[pid].items.push(item);
    });
    return order;
  }

  /* Creates real orders, order_items, payments (and donations/donation_items)
     in Supabase. Never sends prices, totals, statuses, card numbers, or CVCs. */
  async function submitOrderToSupabase(payload) {
    if (!window.sb) throw new Error("Supabase client is unavailable.");

    var userRes = await window.sb.auth.getUser();
    var user = userRes && userRes.data && userRes.data.user;
    if (!user) throw new Error("Please sign in before placing an order.");

    if (window.getWafraUserProfile) {
      var prof = await window.getWafraUserProfile();
      if (!prof || String(prof.role || "").toLowerCase() !== "customer") {
        throw new Error("Orders can only be placed with an active customer account.");
      }
    }

    var personalHyd = await hydrateItems(payload.personal || []);
    var donationHyd = await hydrateItems(payload.donation || []);

    if (personalHyd.unavailable.length || donationHyd.unavailable.length) {
      var badNames = personalHyd.unavailable.concat(donationHyd.unavailable).map(function (x) { return x.name; }).join(", ");
      throw new Error("Some items in your cart are no longer available (" + badNames + "). Please review your cart at Checkout.");
    }

    var personalItems = personalHyd.items;
    var donationItems = donationHyd.items;
    if (!personalItems.length && !donationItems.length) {
      throw new Error("Your order has no items.");
    }

    var personalGroups = groupByPartner(personalItems);
    var donationGroups = groupByPartner(donationItems);

    var dbOrderIds = [];
    var dbPaymentIds = [];
    var dbDonationIds = [];
    var serverPersonalTotal = 0;
    var serverDonationTotal = 0;

    var personalMethod = payload.method === "cash" ? "cash" : "card_demo";
    var rawCharityId = payload.choice && payload.choice.charity && payload.choice.charity.id;
    var charityId = (rawCharityId != null && /^\d+$/.test(String(rawCharityId))) ? Number(rawCharityId) : null;

    // 1. Personal orders (grouped by partner_id)
    for (var i = 0; i < personalGroups.length; i++) {
      var grp = personalGroups[i];
      var ordRes = await window.sb
        .from("orders")
        .insert({
          customer_id: user.id,
          partner_id: grp.partnerId,
          order_type: "self_meal"
        })
        .select("id")
        .single();
      if (ordRes.error) throw ordRes.error;
      var ordId = ordRes.data.id;

      var oiPayload = grp.items.map(function (it) {
        return {
          order_id: ordId,
          menu_item_id: Number(it.menuItemId),
          quantity: Math.max(1, Math.round(Number(it.qty) || 1))
        };
      });
      var oiRes = await window.sb.from("order_items").insert(oiPayload);
      if (oiRes.error) throw oiRes.error;

      // Read back the server-calculated total_amount
      var ordRead = await window.sb
        .from("orders")
        .select("id, total_amount, status")
        .eq("id", ordId)
        .single();
      if (ordRead.error) throw ordRead.error;
      serverPersonalTotal += Number(ordRead.data.total_amount || 0);

      // Insert pending payment (server trigger sets payments.amount = orders.total_amount)
      var payRes = await window.sb
        .from("payments")
        .insert({
          order_id: ordId,
          method: personalMethod,
          idempotency_key: newIdempotencyKey(),
          transaction_ref: (personalMethod === "cash" ? "cash_" : "demo_") + newIdempotencyKey().replace(/-/g, "").slice(0, 16)
        })
        .select("id, amount, status")
        .single();
      if (payRes.error) throw payRes.error;

      dbOrderIds.push(ordId);
      dbPaymentIds.push(payRes.data.id);
    }

    // 2. Customer meal donation orders (grouped by partner_id)
    for (var j = 0; j < donationGroups.length; j++) {
      var dGrp = donationGroups[j];
      var dOrdRes = await window.sb
        .from("orders")
        .insert({
          customer_id: user.id,
          partner_id: dGrp.partnerId,
          order_type: "donation"
        })
        .select("id")
        .single();
      if (dOrdRes.error) throw dOrdRes.error;
      var dOrdId = dOrdRes.data.id;

      var dOiPayload = dGrp.items.map(function (it) {
        return {
          order_id: dOrdId,
          menu_item_id: Number(it.menuItemId),
          quantity: Math.max(1, Math.round(Number(it.qty) || 1))
        };
      });
      var dOiRes = await window.sb.from("order_items").insert(dOiPayload);
      if (dOiRes.error) throw dOiRes.error;

      var dOrdRead = await window.sb
        .from("orders")
        .select("id, total_amount, status")
        .eq("id", dOrdId)
        .single();
      if (dOrdRead.error) throw dOrdRead.error;
      serverDonationTotal += Number(dOrdRead.data.total_amount || 0);

      var dPayRes = await window.sb
        .from("payments")
        .insert({
          order_id: dOrdId,
          method: "card_demo",
          idempotency_key: newIdempotencyKey(),
          transaction_ref: "don_" + newIdempotencyKey().replace(/-/g, "").slice(0, 16)
        })
        .select("id, amount, status")
        .single();
      if (dPayRes.error) throw dPayRes.error;

      var donRes = await window.sb
        .from("donations")
        .insert({
          donor_user_id: user.id,
          donor_type: "customer",
          partner_id: dGrp.partnerId,
          charity_id: charityId,
          order_id: dOrdId
        })
        .select("id")
        .single();
      if (donRes.error) throw donRes.error;

      var diPayload = dGrp.items.map(function (it) {
        return {
          donation_id: donRes.data.id,
          menu_item_id: Number(it.menuItemId),
          quantity: Math.max(1, Math.round(Number(it.qty) || 1))
        };
      });
      var diRes = await window.sb.from("donation_items").insert(diPayload);
      if (diRes.error) throw diRes.error;

      dbOrderIds.push(dOrdId);
      dbPaymentIds.push(dPayRes.data.id);
      dbDonationIds.push(donRes.data.id);
    }

    return {
      primaryOrderId: "WF-" + String(dbOrderIds[0]),
      dbOrderIds: dbOrderIds,
      dbPaymentIds: dbPaymentIds,
      dbDonationIds: dbDonationIds,
      personal: personalItems,
      donation: donationItems,
      serverPersonalTotal: serverPersonalTotal,
      serverDonationTotal: serverDonationTotal,
      serverCombinedTotal: serverPersonalTotal + serverDonationTotal
    };
  }

  window.WafraOrderFlow = {
    hydrateItems: hydrateItems,
    submitOrderToSupabase: submitOrderToSupabase,
    friendlyOrderError: friendlyOrderError
  };
})();
