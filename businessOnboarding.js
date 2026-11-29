/* =====================================================================
   WAFRA (وفرة) — BUSINESS ONBOARDING HELPER
   Shared by business_signup.html, business-pending.html, business-admin.html
   and login.html. Creates the public.users + partners rows only after the
   email address is confirmed, and stages signup documents locally until then.
   Roles still come only from public.users, never from user_metadata.
   ===================================================================== */

(function () {
  "use strict";

  var DB_NAME = "wafra_business_onboarding";
  var DB_VERSION = 1;
  var STORE = "documents";
  var DRAFT_KEY = "pending";

  var DOC_KINDS = [
    { kind: "registration_certificate", label: "Business Registration Certificate" },
    { kind: "operating_license", label: "Food Establishment / Operating License" },
    { kind: "tax_certificate", label: "Tax Registration Certificate" }
  ];

  /* -------------------------------------------------------------------
     IndexedDB draft: keeps selected files on this device until the user
     confirms their email, then business-pending.html uploads them.
     ------------------------------------------------------------------- */

  function openDb() {
    return new Promise(function (resolve, reject) {
      if (!window.indexedDB) { reject(new Error("This browser cannot store the selected files.")); return; }
      var request = window.indexedDB.open(DB_NAME, DB_VERSION);
      request.onupgradeneeded = function () {
        if (!request.result.objectStoreNames.contains(STORE)) request.result.createObjectStore(STORE);
      };
      request.onsuccess = function () { resolve(request.result); };
      request.onerror = function () { reject(request.error || new Error("Could not open local storage.")); };
    });
  }

  function requestResult(request) {
    return new Promise(function (resolve, reject) {
      request.onsuccess = function () { resolve(request.result); };
      request.onerror = function () { reject(request.error); };
    });
  }

  function transactionDone(tx) {
    return new Promise(function (resolve, reject) {
      tx.oncomplete = function () { resolve(); };
      tx.onerror = function () { reject(tx.error); };
      tx.onabort = function () { reject(tx.error); };
    });
  }

  async function saveDraft(email, payload) {
    var db = await openDb();
    try {
      var tx = db.transaction(STORE, "readwrite");
      tx.objectStore(STORE).put({ email: email, payload: payload, savedAt: Date.now() }, DRAFT_KEY);
      await transactionDone(tx);
      return true;
    } finally {
      db.close();
    }
  }

  async function loadDraft(email) {
    var db = await openDb();
    try {
      var tx = db.transaction(STORE, "readonly");
      var data = await requestResult(tx.objectStore(STORE).get(DRAFT_KEY));
      if (!data || String(data.email || "").toLowerCase() !== String(email || "").toLowerCase()) return null;
      return data.payload || null;
    } finally {
      db.close();
    }
  }

  async function clearDraft() {
    var db = await openDb();
    try {
      var tx = db.transaction(STORE, "readwrite");
      tx.objectStore(STORE).delete(DRAFT_KEY);
      await transactionDone(tx);
      return true;
    } finally {
      db.close();
    }
  }

  /* -------------------------------------------------------------------
     Metadata normalisation
     ------------------------------------------------------------------- */

  function text(value) {
    return value == null ? "" : String(value).trim();
  }

  function dateOrNull(value) {
    var v = text(value);
    return v || null;
  }

  function metadata(user) {
    var raw = (user && user.user_metadata) || {};
    var meta = {
      signup_type: text(raw.signup_type),
      name: text(raw.name) || text(raw.full_name) || text(user && user.email),
      phone: text(raw.phone),
      owner_position: text(raw.owner_position),
      business_name: text(raw.business_name),
      business_type: text(raw.business_type),
      business_category: text(raw.business_category),
      business_phone: text(raw.business_phone),
      business_email: text(raw.business_email),
      description: text(raw.description),
      address: text(raw.address),
      city: text(raw.city),
      website: text(raw.website),
      social_link: text(raw.social_link),
      license_number: text(raw.license_number),
      license_authority: text(raw.license_authority),
      license_issue_date: dateOrNull(raw.license_issue_date),
      license_expiry_date: dateOrNull(raw.license_expiry_date),
      legal_name: text(raw.legal_name),
      registration_number: text(raw.registration_number),
      tax_number: text(raw.tax_number),
      registration_date: dateOrNull(raw.registration_date),
      legal_structure: text(raw.legal_structure)
    };
    meta.is_business = meta.signup_type === "business" || !!meta.business_name;
    return meta;
  }

  function partnerPayload(meta, user) {
    return {
      user_id: user.id,
      business_name: meta.business_name || "Business application",
      business_type: meta.business_type || null,
      business_category: meta.business_category || null,
      business_phone: meta.business_phone || null,
      business_email: meta.business_email || null,
      description: meta.description || null,
      address: meta.address || null,
      city: meta.city || null,
      website: meta.website || null,
      social_link: meta.social_link || null,
      license_number: meta.license_number || null,
      license_authority: meta.license_authority || null,
      license_issue_date: meta.license_issue_date,
      license_expiry_date: meta.license_expiry_date,
      legal_name: meta.legal_name || null,
      registration_number: meta.registration_number || null,
      tax_number: meta.tax_number || null,
      registration_date: meta.registration_date,
      legal_structure: meta.legal_structure || null,
      owner_position: meta.owner_position || null,
      is_verified: false
    };
  }

  /* -------------------------------------------------------------------
     Supabase reads / writes
     ------------------------------------------------------------------- */

  async function fetchProfile(userId) {
    var result = await window.sb.from("users")
      .select("id,name,email,phone,role,is_active,created_at")
      .eq("id", userId)
      .maybeSingle();
    return { profile: result.data || null, error: result.error || null };
  }

  async function fetchPartner(userId) {
    var result = await window.sb.from("partners")
      .select("*")
      .eq("user_id", userId)
      .maybeSingle();
    return { partner: result.data || null, error: result.error || null };
  }

  async function ensureProfile(user) {
    if (!window.sb) return { ok: false, code: "unavailable", error: new Error("Supabase client is not available") };
    if (!user || !user.id) return { ok: false, code: "no-session", error: new Error("Not signed in") };

    var meta = metadata(user);
    var profileResult = await fetchProfile(user.id);
    if (profileResult.error) return { ok: false, code: "profile-read", error: profileResult.error };

    var partnerResult = await fetchPartner(user.id);
    if (partnerResult.error) return { ok: false, code: "partner-read", error: partnerResult.error };

    var profile = profileResult.profile;
    var partner = partnerResult.partner;

    if (partner) {
      return { ok: true, profile: profile, partner: partner, meta: meta };
    }

    if (!meta.is_business) {
      return { ok: false, code: "not-business", error: new Error("This account does not have a business application.") };
    }

    if (profile && profile.role !== "partner" && profile.role !== "admin") {
      return {
        ok: false,
        code: "role-conflict",
        error: new Error("This email is already registered as a customer. Sign in with that account or use a different email address.")
      };
    }

    if (!profile) {
      var inserted = await window.sb.from("users").insert({
        id: user.id,
        name: meta.name || user.email,
        email: user.email,
        phone: meta.phone || null,
        role: "partner"
      }).select().single();
      if (inserted.error) {
        var retryProfile = await fetchProfile(user.id);
        if (retryProfile.profile) profile = retryProfile.profile;
        else return { ok: false, code: "profile-insert", error: inserted.error };
      } else {
        profile = inserted.data;
      }
    }

    var partnerInsert = await window.sb.from("partners")
      .insert(partnerPayload(meta, user))
      .select()
      .single();

    if (partnerInsert.error) {
      var retryPartner = await fetchPartner(user.id);
      if (retryPartner.partner) partner = retryPartner.partner;
      else return { ok: false, code: "partner-insert", error: partnerInsert.error };
    } else {
      partner = partnerInsert.data;
    }

    return { ok: true, profile: profile, partner: partner, meta: meta };
  }

  /* -------------------------------------------------------------------
     Documents
     ------------------------------------------------------------------- */

  function validateDocument(file) {
    if (!file) return { ok: false, error: new Error("Choose a file first.") };
    var typeOk = /^(application\/pdf|image\/jpeg|image\/png)$/i.test(file.type || "")
      || /\.(pdf|jpe?g|png)$/i.test(file.name || "");
    if (!typeOk) return { ok: false, error: new Error("Choose a PDF, JPG or PNG file.") };
    if (file.size > 5 * 1024 * 1024) return { ok: false, error: new Error("Each document must be 5 MB or smaller.") };
    return { ok: true };
  }

  function safeName(file) {
    return String(file.name || "document").replace(/[^a-zA-Z0-9._-]/g, "_");
  }

  async function uploadDocument(partner, kind, file) {
    if (!window.sb) return { ok: false, error: new Error("Supabase client is not available") };
    var valid = validateDocument(file);
    if (!valid.ok) return valid;

    var path = partner.id + "/" + kind + "-" + Date.now() + "-" + safeName(file);
    var upload = await window.sb.storage.from("partner-documents").upload(path, file, {
      contentType: file.type || "application/octet-stream",
      upsert: false
    });
    if (upload.error) return { ok: false, error: upload.error };

    var existing = await window.sb.from("partner_documents")
      .select("id,storage_path")
      .eq("partner_id", partner.id)
      .eq("kind", kind)
      .maybeSingle();

    var saved = await window.sb.from("partner_documents").upsert({
      partner_id: partner.id,
      kind: kind,
      file_name: file.name,
      storage_path: path,
      mime_type: file.type || null,
      size_bytes: file.size
    }, { onConflict: "partner_id,kind" }).select().single();

    if (saved.error) {
      await window.sb.storage.from("partner-documents").remove([path]);
      return { ok: false, error: saved.error };
    }

    if (existing.data && existing.data.storage_path && existing.data.storage_path !== path) {
      await window.sb.storage.from("partner-documents").remove([existing.data.storage_path]);
    }

    return { ok: true, row: saved.data };
  }

  function menuImagePath(url) {
    if (!url) return null;
    var marker = "/storage/v1/object/public/menu-images/";
    var at = String(url).indexOf(marker);
    return at === -1 ? null : decodeURIComponent(String(url).slice(at + marker.length));
  }

  async function uploadLogo(partner, file) {
    if (!window.sb) return { ok: false, error: new Error("Supabase client is not available") };
    if (!file) return { ok: false, error: new Error("Choose a logo first.") };
    var typeOk = /^(image\/jpeg|image\/png|image\/webp)$/i.test(file.type || "")
      || /\.(jpe?g|png|webp)$/i.test(file.name || "");
    if (!typeOk) return { ok: false, error: new Error("Choose a JPG, PNG or WEBP logo.") };
    if (file.size > 5 * 1024 * 1024) return { ok: false, error: new Error("The logo must be 5 MB or smaller.") };

    var path = partner.id + "/logo-" + Date.now() + "-" + safeName(file);
    var upload = await window.sb.storage.from("menu-images").upload(path, file, {
      contentType: file.type || "image/png",
      upsert: false
    });
    if (upload.error) return { ok: false, error: upload.error };

    var publicUrl = window.sb.storage.from("menu-images").getPublicUrl(path);
    var url = publicUrl.data && publicUrl.data.publicUrl;
    var update = await window.sb.from("partners").update({ logo_url: url }).eq("id", partner.id).select().single();
    if (update.error) {
      await window.sb.storage.from("menu-images").remove([path]);
      return { ok: false, error: update.error };
    }

    var oldPath = menuImagePath(partner.logo_url);
    if (oldPath) await window.sb.storage.from("menu-images").remove([oldPath]);

    return { ok: true, url: url, partner: update.data };
  }

  async function loadDocuments(partnerId) {
    if (!window.sb) return { rows: [], error: new Error("Supabase client is not available") };
    var result = await window.sb.from("partner_documents")
      .select("id,kind,file_name,storage_path,mime_type,size_bytes,created_at")
      .eq("partner_id", partnerId);
    return { rows: result.data || [], error: result.error || null };
  }

  window.WafraBusiness = {
    DOC_KINDS: DOC_KINDS,
    metadata: metadata,
    ensureProfile: ensureProfile,
    fetchProfile: fetchProfile,
    fetchPartner: fetchPartner,
    saveDraft: saveDraft,
    loadDraft: loadDraft,
    clearDraft: clearDraft,
    uploadDocument: uploadDocument,
    uploadLogo: uploadLogo,
    loadDocuments: loadDocuments,
    menuImagePath: menuImagePath
  };
})();
