// Shared by every dashboard page: the Supabase client, the sign-in guard, calls to the Link Check
// API, the header and small rendering helpers. Everything a checked page supplies (addresses,
// titles, reasons, file names, device labels) is attacker-controlled, so pages are built from DOM
// nodes and textContent only, never innerHTML.

export const config = window.LINKCHECK;

// A session comes only from the sign-in form, never from an #access_token in a link.
export const db = window.supabase.createClient(config.supabaseUrl, config.supabaseKey, {
  auth: { detectSessionInUrl: false },
});

export const UNREACHABLE = "Couldn't reach Link Check. Check your connection and try again.";

// Goes to the sign-in page. The promise never settles, so the caller stops here.
export function toSignIn() {
  location.replace("index.html");
  return new Promise(() => {});
}

let signingOut = false;

// Signs out of this browser. Supabase forgets the session first, then revokes it on the server;
// the page waits for that before leaving, even when it fails.
export async function signOut() {
  signingOut = true;
  await db.auth.signOut({ scope: "local" }).catch(() => {});
  return toSignIn();
}

// The signed-in admin's company, and the header filled in. Without a session, now or later (signed
// out in another tab, or expired and no longer refreshable), the page goes back to sign-in. So does
// an account without a company, where the "Name your company" step picks it up.
export async function requireOrganization() {
  const { data } = await db.auth.getSession();
  if (!data.session) return toSignIn();
  db.auth.onAuthStateChange((event) => {
    if (event === "SIGNED_OUT" && !signingOut) toSignIn();
  });
  const organization = await read(db.from("organizations").select("id, name").maybeSingle());
  if (!organization) return toSignIn();
  showCompany(organization.name);
  const button = document.getElementById("sign-out");
  button.addEventListener("click", () => {
    button.disabled = true;
    signOut();
  });
  return organization;
}

// A Supabase query's data. A rejected token ends the session; any other failure throws.
export async function read(query) {
  const { data, error, status } = await query;
  if (status === 401) return signOut();
  if (error) throw error;
  return data;
}

// Calls the Link Check API as the signed-in admin and returns { status, body }. Throws when the
// API can't be reached; a rejected token ends the session.
export async function api(method, path, body) {
  const { data } = await db.auth.getSession();
  if (!data.session) return toSignIn();
  const headers = { Authorization: `Bearer ${data.session.access_token}` };
  if (body) headers["Content-Type"] = "application/json";
  const response = await fetch(config.apiUrl + path, { method, headers, body: body && JSON.stringify(body) });
  if (response.status === 401) return signOut();
  return { status: response.status, body: await response.json().catch(() => ({})) };
}

export function showCompany(name) {
  document.getElementById("org-name").textContent = name;
}

// An element with the given properties. Children that are strings become text, never markup.
export function el(tag, props = {}, ...children) {
  const node = Object.assign(document.createElement(tag), props);
  node.append(...children.filter((child) => child != null && child !== false));
  return node;
}

const VERDICTS = { safe: "Safe", suspicious: "Suspicious", dangerous: "Dangerous" };

export function verdictClass(verdict) {
  return Object.hasOwn(VERDICTS, verdict) ? verdict : "";
}

export function verdictBadge(verdict, large = false) {
  const kind = verdictClass(verdict);
  const className = ["badge", kind, large && "large"].filter(Boolean).join(" ");
  return el("span", { className, textContent: VERDICTS[kind] || verdict });
}

// The device's label, or the start of its ID when it has none.
export function deviceName(device) {
  if (!device) return "—";
  return device.label || `Device ${device.uid.slice(0, 8)}`;
}

const shortDate = new Intl.DateTimeFormat(undefined, { month: "short", day: "numeric", hour: "numeric", minute: "2-digit" });
const longDate = new Intl.DateTimeFormat(undefined, { dateStyle: "medium", timeStyle: "medium" });

// Rails saves UTC times in columns without a time zone, so a time without an offset is UTC.
// Fractions are cut to milliseconds, the most every browser parses.
function toDate(value) {
  const iso = value.replace(/(\.\d{3})\d+/, "$1");
  return new Date(/(Z|[+-]\d\d:\d\d)$/i.test(iso) ? iso : `${iso}Z`);
}

// "Just now", "5 min ago", "3 hours ago", then the date.
export function ago(value) {
  const minutes = Math.floor((Date.now() - toDate(value)) / 60000);
  if (minutes < 1) return "Just now";
  if (minutes < 60) return `${minutes} min ago`;
  const hours = Math.floor(minutes / 60);
  if (hours < 24) return hours === 1 ? "1 hour ago" : `${hours} hours ago`;
  return shortDate.format(toDate(value));
}

export function fullTime(value) {
  return longDate.format(toDate(value));
}

// Disables a button and shows what it's doing. The returned function puts it back.
export function busy(button, label) {
  const idle = button.textContent;
  button.disabled = true;
  button.textContent = label;
  return () => {
    button.disabled = false;
    button.textContent = idle;
  };
}

// Fills a message box ("ok" or "error") with a sentence and an optional list of lines.
export function say(box, kind, text, lines = []) {
  box.className = `message ${kind}`;
  box.replaceChildren(text);
  if (lines.length) box.append(el("ul", {}, ...lines.map((line) => el("li", { textContent: line }))));
  box.hidden = false;
}

// Puts a failed load in place of the page's content, with a way to try again.
export function showLoadError(container, text) {
  container.removeAttribute("aria-busy");
  const notice = el("div", { className: "card notice" },
    el("p", { textContent: text }),
    el("button", { type: "button", className: "button secondary", textContent: "Try again", onclick: () => location.reload() }));
  notice.setAttribute("role", "alert");
  container.replaceChildren(notice);
}
