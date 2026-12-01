// The latest 100 checks, kept current by Realtime and by a fresh load whenever the tab comes back.
import { ago, db, deviceName, el, fullTime, read, requireOrganization, showLoadError, verdictBadge } from "./app.js";

const COLUMNS = "id, created_at, verdict, host, url, reasons, trigger, overridden_at, device:devices(label, uid)";

const list = document.getElementById("list");
const rows = document.getElementById("rows");
const empty = document.getElementById("empty");

let organization;
let shown = null; // ids on screen, so new ones can be highlighted; null until the first load
let latest = 0;
let timer;

function row(check, fresh) {
  const reason = Array.isArray(check.reasons) ? check.reasons[0] : null;
  const tags = [
    check.trigger === "link" && el("span", { className: "tag", textContent: "Right-click check" }),
    check.overridden_at && el("span", { className: "tag warn", textContent: "Opened anyway" }),
  ].filter(Boolean);
  // The row opens the check's own page; the checked address itself is never a link.
  return el("li", { className: fresh ? "fresh" : "" },
    el("a", { className: "row", id: `check-${check.id}`, href: `check.html?id=${encodeURIComponent(check.id)}` },
      el("span", { className: "verdict" }, verdictBadge(check.verdict)),
      el("span", { className: "site" },
        el("span", { className: "host", textContent: check.host || check.url }),
        tags.length > 0 && el("span", { className: "tags" }, ...tags)),
      el("span", { className: "reason", textContent: reason?.text || "No warning signs" }),
      el("span", { className: "device", textContent: deviceName(check.device) }),
      el("time", { className: "when", dateTime: check.created_at, title: fullTime(check.created_at), textContent: ago(check.created_at) })));
}

function render(checks) {
  const focused = document.activeElement?.closest(".row")?.id;
  list.removeAttribute("aria-busy");
  list.hidden = checks.length === 0;
  empty.hidden = checks.length > 0;
  rows.replaceChildren(...checks.map((check) => row(check, shown !== null && !shown.has(check.id))));
  shown = new Set(checks.map((check) => check.id));
  if (focused) document.getElementById(focused)?.focus({ preventScroll: true });
}

async function refresh() {
  const run = ++latest;
  const checks = await read(db.from("checks").select(COLUMNS)
    .eq("organization_id", organization.id)
    .order("created_at", { ascending: false })
    .order("id", { ascending: false })
    .limit(100));
  if (run === latest) render(checks);
}

// One load covers a burst of events. A failed load keeps the list on screen; the next event or
// return to the tab tries again.
function refreshSoon() {
  clearTimeout(timer);
  timer = setTimeout(() => refresh().catch(() => {}), 300);
}

async function main() {
  organization = await requireOrganization();
  await refresh();
  // Changes saved while the connection was down aren't replayed, and they only stream from the
  // server's "Subscribed to PostgreSQL" notice on, a moment after SUBSCRIBED. Both load again.
  db.channel(`checks:${organization.id}`)
    .on("postgres_changes", { event: "*", schema: "public", table: "checks", filter: `organization_id=eq.${organization.id}` }, refreshSoon)
    .on("system", {}, (notice) => {
      if (notice.extension === "postgres_changes" && notice.status === "ok") refreshSoon();
    })
    .subscribe((status) => {
      if (status === "SUBSCRIBED") refreshSoon();
    });
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "visible") refreshSoon();
  });
  addEventListener("focus", refreshSoon);
  setInterval(() => {
    for (const time of rows.querySelectorAll("time")) time.textContent = ago(time.dateTime);
  }, 30000);
}

main().catch(() => showLoadError(document.getElementById("content"), "Couldn't load your checks."));
