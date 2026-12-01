// One check: the verdict and why, and what the sandbox saw.
import { db, deviceName, el, fullTime, read, requireOrganization, showLoadError, verdictBadge, verdictClass } from "./app.js";

const COLUMNS = "id, created_at, verdict, url, host, final_url, reasons, redirects, page_title, download_filename, " +
  "sandbox_error, decisions_error, duration_ms, screenshot_path, overridden_at, trigger, device:devices(label, uid)";

// What each saved decisions_error code means.
const GEMINI_PROBLEMS = {
  no_key: "Gemini wasn't asked: no Gemini API key is saved in Settings.",
  bad_key: "Google rejected the Gemini API key saved in Settings.",
  rate_limited: "The Gemini API key was over its rate limit.",
  blocked: "Gemini declined to answer about this page.",
};

const content = document.getElementById("content");

// A definition list of the pairs that have a value. Values are text or DOM nodes.
function facts(pairs) {
  const items = pairs.filter(([, value]) => value);
  if (items.length === 0) return null;
  return el("dl", { className: "facts" }, ...items.flatMap(([term, value]) => [el("dt", { textContent: term }), el("dd", {}, value)]));
}

function mono(text) {
  return el("span", { className: "mono", textContent: text });
}

// The checked address is shown as text only: it may be a phishing page.
function summary(check) {
  return el("section", { className: `card summary ${verdictClass(check.verdict)}` },
    el("div", { className: "summary-head" }, verdictBadge(check.verdict, true), el("h1", { textContent: check.host || check.url })),
    el("p", { className: "url", textContent: check.url }),
    facts([
      ["Checked", fullTime(check.created_at)],
      ["Device", deviceName(check.device)],
      ["How", check.trigger === "link" ? "Right-click check" : "Opened a link"],
      ["Time taken", check.duration_ms != null && `${(check.duration_ms / 1000).toFixed(1)} s`],
      ["Opened anyway", check.overridden_at && fullTime(check.overridden_at)],
    ]));
}

function reasonItem(reason) {
  const level = ["danger", "warning"].includes(reason.level) ? reason.level : "";
  return el("li", {},
    el("span", { className: "reason-text" }, el("span", { className: `dot ${level}` }), el("span", { textContent: reason.text })),
    typeof reason.probability === "number" && el("span", { className: "chip", textContent: `${Math.round(reason.probability * 100)}%` }));
}

function why(check) {
  const reasons = Array.isArray(check.reasons) ? check.reasons : [];
  const gemini = Object.hasOwn(GEMINI_PROBLEMS, check.decisions_error) ? GEMINI_PROBLEMS[check.decisions_error] : "Gemini didn't answer.";
  const notes = [
    check.sandbox_error && `The sandbox couldn't open the site: ${check.sandbox_error.replace(/\.$/, "")}.`,
    check.decisions_error && `${gemini} The verdict comes from Link Check's own rules.`,
  ].filter(Boolean);
  return el("section", { className: "why" },
    el("h2", { className: "section-title", textContent: "Why" }),
    el("ul", { className: "card reasons" }, ...(reasons.length ? reasons.map(reasonItem) : [el("li", { textContent: "No warning signs found." })])),
    notes.length > 0 && el("ul", { className: "plain-facts" }, ...notes.map((text) => el("li", { textContent: text }))));
}

function sandbox(check, screenshotUrl) {
  const redirects = Array.isArray(check.redirects) ? check.redirects : [];
  const shot = screenshotUrl && el("img", { className: "shot loading", src: screenshotUrl, alt: `Screenshot of ${check.host} in the sandbox` });
  if (shot) {
    shot.addEventListener("load", () => shot.classList.remove("loading"));
    shot.addEventListener("error", () => shot.remove());
  }
  const details = facts([
    ["Page title", check.page_title],
    ["Final address", check.final_url && check.final_url !== check.url && mono(check.final_url)],
    ["Download attempt", check.download_filename && mono(check.download_filename)],
    ["Redirects", redirects.length > 1 && el("ol", { className: "redirects" }, ...redirects.map((hop) => el("li", { textContent: String(hop) })))],
  ]);
  if (!shot && !details) return null;
  return el("section", { className: "seen" }, el("h2", { className: "section-title", textContent: "What the sandbox saw" }), shot, details);
}

// A short-lived address for the screenshot. Storage only signs files in this company's folder.
// Without one the check still shows, just without the picture.
async function screenshotUrl(path) {
  if (!path) return null;
  const { data } = await db.storage.from("screenshots").createSignedUrl(path, 3600).catch(() => ({}));
  return data?.signedUrl || null;
}

async function main() {
  await requireOrganization();
  const id = new URLSearchParams(location.search).get("id") || "";
  const check = /^\d{1,18}$/.test(id) ? await read(db.from("checks").select(COLUMNS).eq("id", id).maybeSingle()) : null;
  content.removeAttribute("aria-busy");
  if (!check) {
    return content.replaceChildren(el("div", { className: "card notice" },
      el("p", { textContent: "This check isn't in your company's list." }),
      el("a", { className: "button secondary", href: "checks.html", textContent: "See all checks" })));
  }
  document.title = `${check.host} · Link Check`;
  const seen = sandbox(check, await screenshotUrl(check.screenshot_path));
  content.replaceChildren(summary(check), el("div", { className: seen ? "detail-grid with-sandbox" : "detail-grid" }, why(check), seen));
}

main().catch(() => showLoadError(content, "Couldn't load this check."));
