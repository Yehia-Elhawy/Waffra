#!/usr/bin/env node
/* =====================================================================
   Wafra Repository Verification Script (node scripts/verify.cjs)
   Zero-dependency check for:
     1. JavaScript syntax in all assets/js/*.js and inline HTML <script>s
     2. Broken local href/src links across all HTML pages
     3. Unreferenced media files in assets/images and assets/videos
     4. Accidental secret / service_role leaks
   ===================================================================== */

const fs = require("fs");
const path = require("path");
const vm = require("vm");

const root = path.resolve(__dirname, "..");

function walk(dir, out = []) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    if (entry.name === ".git" || entry.name === "node_modules") continue;
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) walk(full, out);
    else out.push(path.relative(root, full).replace(/\\/g, "/"));
  }
  return out;
}

const files = walk(root);
let errors = 0;

// 1. External JS syntax
const jsFiles = files.filter((f) => f.endsWith(".js"));
for (const rel of jsFiles) {
  try {
    new vm.Script(fs.readFileSync(path.join(root, rel), "utf8"), { filename: rel });
  } catch (err) {
    console.error("[JS SYNTAX]", rel, "->", err.message);
    errors++;
  }
}

// 2. HTML inline <script> syntax + local href/src verification
const htmlFiles = files.filter((f) => f.endsWith(".html"));
let inlineScripts = 0;
let checkedLinks = 0;

for (const rel of htmlFiles) {
  const html = fs.readFileSync(path.join(root, rel), "utf8");

  const scriptRe = /<script(?![^>]*\bsrc=)[^>]*>([\s\S]*?)<\/script>/gi;
  let sm;
  let idx = 0;
  while ((sm = scriptRe.exec(html)) !== null) {
    idx++;
    inlineScripts++;
    try {
      new vm.Script(sm[1], { filename: `${rel}#script${idx}` });
    } catch (err) {
      console.error("[INLINE JS]", `${rel}#script${idx}`, "->", err.message);
      errors++;
    }
  }

  const attrRe = /(?:href|src)=["']([^"'#?]+)["']/gi;
  let am;
  while ((am = attrRe.exec(html)) !== null) {
    const val = am[1].trim();
    if (!val || /^(https?:|mailto:|tel:|data:|javascript:)/i.test(val)) continue;
    checkedLinks++;
    const target = val.replace(/^\//, "");
    if (!fs.existsSync(path.join(root, target))) {
      console.error("[BROKEN LINK]", rel, "->", val);
      errors++;
    }
  }
}

// 3. Unreferenced media warning
const codeCorpus = files
  .filter((f) => /\.(html|js|css|json|sql)$/i.test(f))
  .map((f) => fs.readFileSync(path.join(root, f), "utf8"))
  .join("\n");

const unusedMedia = files.filter((f) => {
  if (!f.startsWith("assets/images/") && !f.startsWith("assets/videos/")) return false;
  const base = path.basename(f);
  return !codeCorpus.includes(f) && !codeCorpus.includes(base);
});
if (unusedMedia.length) {
  console.warn("[UNUSED MEDIA]", unusedMedia.length, "file(s):", unusedMedia.join(", "));
}

// 4. Secret scan (never commit service_role keys or Supabase management tokens)
const secretRe = /\b(sb_secret_|sbp_[a-zA-Z0-9]{20,}|service_role["']?\s*[:=]\s*["']eyJ)/;
for (const rel of files.filter((f) => /\.(html|js|css|json|md|sql)$/i.test(f))) {
  if (secretRe.test(fs.readFileSync(path.join(root, rel), "utf8"))) {
    console.error("[SECRET LEAK]", rel);
    errors++;
  }
}

console.log(
  `Checked ${jsFiles.length} JS files, ${htmlFiles.length} HTML files (${inlineScripts} inline scripts, ${checkedLinks} local links).`
);
console.log(`Unused media: ${unusedMedia.length} | Errors: ${errors}`);
process.exit(errors ? 1 : 0);
