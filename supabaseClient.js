// ═════════════════════════════════════════════════════════════════
// WAFRA (وفرة) — Supabase Client & Auth Helper
// ═════════════════════════════════════════════════════════════════

const SUPABASE_URL = "https://jejpxpvqtxfxbwvhkmsz.supabase.co";
const SUPABASE_ANON_KEY = "sb_publishable_UPXfw8qJiFwNaqkFFrEVfg_HMC9gvIW";

if (typeof supabase === "undefined") {
  console.error("Supabase CDN script not loaded before supabaseClient.js");
}

// Initialize Supabase Client globally as window.sb
window.sb = (typeof supabase !== "undefined")
  ? supabase.createClient(SUPABASE_URL, SUPABASE_ANON_KEY)
  : null;

// User-friendly error message translator
window.friendlyAuthError = function(err) {
  if (!err) return "";
  const m = (err.message || String(err)).toLowerCase();
  if (m.includes("failed to fetch") || m.includes("networkerror")) {
    return "Network error: Unable to reach the server. Please check your connection.";
  }
  if (m.includes("invalid login credentials")) {
    return "Invalid email or password. Please try again.";
  }
  if (m.includes("email not confirmed")) {
    return "Please confirm your email address before logging in.";
  }
  if (m.includes("user already registered")) {
    return "This email is already registered. Please log in instead.";
  }
  if (m.includes("password should be at least")) {
    return "Password must be at least 6 characters long.";
  }
  return err.message || "An unexpected error occurred. Please try again.";
};

// Check active session
window.getWafraSession = async function() {
  if (!window.sb) return null;
  const { data: { session }, error } = await window.sb.auth.getSession();
  if (error || !session) return null;
  return session;
};

// Fetch current user profile with role
window.getWafraUserProfile = async function() {
  const session = await window.getWafraSession();
  if (!session || !session.user) return null;

  const { data: profile, error } = await window.sb
    .from("users")
    .select("*")
    .eq("id", session.user.id)
    .single();

  if (error) {
    console.warn("Could not fetch user profile:", error.message);
    return {
      id: session.user.id,
      email: session.user.email,
      name: session.user.user_metadata?.name || "User",
      role: session.user.user_metadata?.role || "customer"
    };
  }

  return profile;
};

// Global logout helper
window.wafraSignOut = async function(redirectUrl = "login.html") {
  if (window.sb) {
    try {
      await window.sb.auth.signOut();
    } catch (e) {
      console.warn("Error signing out:", e);
    }
  }
  try {
    localStorage.removeItem("wafra_pending_profile");
  } catch (e) {}
  if (redirectUrl) {
    window.location.href = redirectUrl;
  }
};

// Payment gateway Edge Function invoker
window.invokeMockPayment = async function(orderId) {
  if (!window.sb) throw new Error("Supabase is not initialized");
  const idempotencyKey = (crypto && crypto.randomUUID) 
    ? crypto.randomUUID() 
    : ("key_" + Date.now() + "_" + Math.random().toString(36).substring(2, 9));
  
  const { data, error } = await window.sb.functions.invoke("create-payment", {
    body: {
      order_id: Number(orderId),
      idempotency_key: idempotencyKey
    }
  });

  if (error) throw error;
  return data; // contains { checkout_url, transaction_ref, amount, status }
};
