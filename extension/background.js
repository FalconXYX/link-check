// Link Check background worker (Manifest V3).
//
// Every top-level navigation to a site that isn't trusted yet is redirected by a
// declarativeNetRequest rule to check.html *before the request is sent*, so the
// browser never contacts the site. check.html asks the Link Check server, which
// opens the link in its sandbox. Only a "safe" verdict lets the tab load it: trusted
// for days when the server says so, otherwise allowed in that tab for two minutes.

const DEFAULT_SERVER_URL = "https://link-check-api.vercel.app";
// The admin dashboard, at parthjain.ca and at the github.io address that redirects there. github.io is
// a host where anyone can publish, so without its own rule every dashboard page would wait for a check.
const DASHBOARD_PAGES = "^https?://(falconxyx\\.github\\.io|parthjain\\.ca)/link-check([/?#]|$)";
const RULE = {
  INTERCEPT_ALL: 1000, // priority 1: every http(s) top-level navigation, form posts included
  TRUSTED_DOMAINS: 1001, // priority 2: domains that passed a check recently
  USER_CONTENT: 1002, // priority 3: hosts where anyone can publish (beats top sites)
  ORG_ALLOW: 1004, // priority 4: company allowlist, company domains, the server itself
  DASHBOARD: 1005, // priority 4: the admin dashboard on GitHub Pages
  LOCAL_ALLOW_BASE: 1100, // priority 4: intranet names and private addresses
  TRUSTED_URL_BASE: 2000, // priority 4: single pages on user-content hosts that passed
};
const MAX_TRUSTED_URLS = 500;
const MAX_PAGE_PATTERN = 2048; // longer single-page rules are left out; the page is allowed once instead
const ALLOW_RULE_BASE = 5000; // session rules: one-time allows in one tab
const ONE_TIME_MS = 2 * 60 * 1000;
// The server may wait 55 s on a sandbox that's starting up, then on Gemini.
const CHECK_TIMEOUT_MS = 75 * 1000;
const DAY_MS = 24 * 60 * 60 * 1000;
const EXPIRE_ALARM = "expire-allows";
const MAIN_FRAME = ["main_frame"];
const ALLOW = { type: "allow" };
const ANY_WEB_URL = "^https?://.*";
const CHECK_PAGE = chrome.runtime.getURL("check.html");
const OPTIONS_PAGE = chrome.runtime.getURL("options.html");
const TO_CHECK_PAGE = { type: "redirect", redirect: { regexSubstitution: `${CHECK_PAGE}#\\0` } };

// Intranet names, .local-style suffixes, loopback and RFC 1918 addresses are never sent out.
// Kept as several small patterns: Chrome rejects any regex over 2 KB once compiled.
const LOCAL_DOMAINS = ["localhost", "local", "internal", "lan", "corp", "home.arpa"];
const LOCAL_REGEXES = [
  "^https?://[^/.:?#]+(:[0-9]+)?([/?#]|$)", // single-label names like http://intranet/
  "^https?://(127|10)\\.[0-9.]+(:[0-9]+)?([/?#]|$)",
  "^https?://192\\.168\\.[0-9.]+(:[0-9]+)?([/?#]|$)",
  "^https?://172\\.(1[6-9]|2[0-9]|3[01])\\.[0-9.]+(:[0-9]+)?([/?#]|$)",
  "^https?://\\[::1\\]",
];

// ---------- helpers ----------

// Rules, the trust store and the allow list are read-modify-write: one change at a time.
let queue = Promise.resolve();
function serial(task) {
  const run = queue.then(task);
  queue = run.catch(() => {});
  return run;
}

const escapeRegex = (text) => text.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");

// One exact address: origin, path and query, with any fragment. A literal after "^" doesn't count
// toward Chrome's 2 KB regex limit, so these work at any length.
const addressPattern = (address) => `^${escapeRegex(address)}(#.*)?$`;

// The address as Chrome matches it: no user info or fragment, and a bare "?" kept.
function pageAddress(url) {
  const parsed = new URL(url);
  parsed.username = "";
  parsed.password = "";
  parsed.hash = "";
  return parsed.href;
}

// Hostnames the way requestDomains needs them (lowercase punycode, only [a-z0-9.-]).
// Chrome rejects a whole rule update over one bad entry, so anything else is dropped.
function cleanDomains(list) {
  const hosts = (Array.isArray(list) ? list : []).map((entry) => {
    try {
      return new URL(`http://${String(entry).trim().replace(/^[a-z][a-z0-9+.-]*:\/\//i, "")}`).hostname;
    } catch (_) {
      return "";
    }
  });
  return [...new Set(hosts.filter((host) => /^[a-z0-9-]+(\.[a-z0-9-]+)*$/.test(host)))];
}

function hostMatches(host, domains) {
  return domains.some((domain) => host === domain || host.endsWith(`.${domain}`));
}

// Hosts where anyone can publish: the server's list once a config is stored, before that the copy
// shipped in rules/user_content_hosts.json (otherwise the top-sites rule would let them through).
let builtInUserContent = null;
async function userContentHosts(config) {
  if (Array.isArray(config?.user_content_hosts)) return cleanDomains(config.user_content_hosts);
  builtInUserContent ||= fetch(chrome.runtime.getURL("rules/user_content_hosts.json"))
    .then((response) => response.json())
    .catch(() => []);
  return cleanDomains(await builtInUserContent);
}

const isUserContent = async (host, config) => hostMatches(host, await userContentHosts(config));

function webUrl(raw) {
  try {
    const url = new URL(raw);
    return /^https?:$/.test(url.protocol) ? url.href : null;
  } catch (_) {
    return null;
  }
}

function hostOf(url) {
  try {
    return new URL(url).hostname;
  } catch (_) {
    return "";
  }
}

// ---------- settings ----------

async function getSettings() {
  let managed = {};
  try {
    managed = await chrome.storage.managed.get(null);
  } catch (_) {
    managed = {};
  }
  const local = await chrome.storage.local.get(["serverUrl", "orgKey", "deviceLabel", "deviceId"]);
  let deviceId = local.deviceId;
  if (!deviceId) {
    deviceId = crypto.randomUUID();
    await chrome.storage.local.set({ deviceId });
  }
  return {
    serverUrl: (managed.serverUrl || local.serverUrl || DEFAULT_SERVER_URL).trim().replace(/\/+$/, ""),
    // Keys are letters and digits; dropping anything else (pasted spaces, invisible characters) keeps the header valid.
    orgKey: (managed.orgKey || local.orgKey || "").replace(/[^\x21-\x7e]/g, ""),
    deviceLabel: (managed.deviceLabel || local.deviceLabel || "").trim(),
    deviceId,
    // The server address has a default, so a policy with the org key alone sets everything up.
    managed: Boolean(managed.orgKey),
  };
}

// Errors are codes: the server's {"error": ...} when it sends one, else http_<status>;
// "unreachable" for network failures and "timeout" for slow answers.
async function api(path, { method = "GET", body, timeoutMs = 30000 } = {}) {
  const settings = await getSettings();
  if (!settings.serverUrl || !settings.orgKey) throw new Error("not_configured");
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    const response = await fetch(`${settings.serverUrl}${path}`, {
      method,
      // A server address that redirects (http:// sent on to https://) is the wrong address: following
      // it would turn a POST into a GET. It fails as "unreachable", which the options page reports.
      redirect: "error",
      headers: {
        Authorization: `Bearer ${settings.orgKey}`,
        "Content-Type": "application/json",
        "X-Device-Id": settings.deviceId,
        // Header values must be Latin-1; the server decodes this.
        "X-Device-Label": encodeURIComponent(settings.deviceLabel),
      },
      body: body ? JSON.stringify(body) : undefined,
      signal: controller.signal,
    });
    const text = await response.text();
    let data = null;
    try {
      data = JSON.parse(text);
    } catch (_) {
      data = null;
    }
    if (!response.ok || !data) throw new Error(typeof data?.error === "string" ? data.error : `http_${response.status}`);
    return data;
  } catch (error) {
    if (error.name === "AbortError") throw new Error("timeout");
    // Every header value is plain ASCII, so a TypeError here is a network failure or a redirect.
    if (error instanceof TypeError) throw new Error("unreachable");
    throw error;
  } finally {
    clearTimeout(timer);
  }
}

// ---------- trust store ----------

async function trustedEntries() {
  const { trusted = {} } = await chrome.storage.local.get("trusted");
  const now = Date.now();
  const live = Object.fromEntries(Object.entries(trusted).filter(([, entry]) => entry.expiresAt > now));
  if (Object.keys(live).length !== Object.keys(trusted).length) {
    await chrome.storage.local.set({ trusted: live });
  }
  return Object.values(live);
}

// The registrable domain the server reported, when it covers this host; otherwise the host itself.
function trustDomain(host, domain) {
  const [clean] = cleanDomains(domain ? [domain] : []);
  return clean && hostMatches(host, [clean]) ? clean : host;
}

async function ruleCovers(entry) {
  const rules = await chrome.declarativeNetRequest.getDynamicRules();
  return rules.some((rule) =>
    entry.kind === "url"
      ? rule.condition.regexFilter === addressPattern(entry.value)
      : rule.id === RULE.TRUSTED_DOMAINS && rule.condition.requestDomains.includes(entry.value),
  );
}

// Trusts a link the server rated safe and trustable. Resolves true once a rule lets it load.
// On user-content hosts only that exact address is trusted: forms and files there often differ
// by query alone (?id=...). Entries from before kept origin + path; they now cover it without a query.
function trust(url, result) {
  return serial(async () => {
    const { config } = await chrome.storage.local.get("config");
    if (!config) return false;
    const parsed = new URL(url);
    const entry = (await isUserContent(parsed.hostname, config))
      ? { kind: "url", value: pageAddress(url) }
      : { kind: "domain", value: trustDomain(parsed.hostname, result.domain) };
    // Too long for a rule: the caller allows the page once instead.
    if (entry.kind === "url" && addressPattern(entry.value).length > MAX_PAGE_PATTERN) return false;
    const key = `${entry.kind}:${entry.value}`;
    const now = Date.now();
    // trustedAt orders the pages: chrome.storage doesn't keep insertion order.
    Object.assign(entry, { trustedAt: now, expiresAt: now + (config.trust_days || 7) * DAY_MS });
    const { trusted = {} } = await chrome.storage.local.get("trusted");
    trusted[key] = entry;
    await chrome.storage.local.set({ trusted });
    await applyRules(config);
    if (await ruleCovers(entry)) return true;
    // Chrome refused the rule: forget the entry so later updates don't retry it.
    const { trusted: latest = {} } = await chrome.storage.local.get("trusted");
    delete latest[key];
    await chrome.storage.local.set({ trusted: latest });
    return false;
  });
}

// ---------- declarativeNetRequest rules ----------

async function applyRules(config) {
  const settings = await getSettings();
  const intercept = { id: RULE.INTERCEPT_ALL, priority: 1, action: TO_CHECK_PAGE, condition: { regexFilter: ANY_WEB_URL, resourceTypes: MAIN_FRAME } };

  const rules = [];
  const userContent = await userContentHosts(config);
  if (userContent.length) {
    rules.push({
      id: RULE.USER_CONTENT,
      priority: 3,
      action: TO_CHECK_PAGE,
      condition: { regexFilter: ANY_WEB_URL, requestDomains: userContent, resourceTypes: MAIN_FRAME },
    });
  }
  const allowDomains = cleanDomains([...(config.allowlist || []), ...(config.protected_domains || []), hostOf(settings.serverUrl)]);
  if (allowDomains.length) {
    rules.push({ id: RULE.ORG_ALLOW, priority: 4, action: ALLOW, condition: { requestDomains: allowDomains, resourceTypes: MAIN_FRAME } });
  }
  rules.push(
    { id: RULE.DASHBOARD, priority: 4, action: ALLOW, condition: { regexFilter: DASHBOARD_PAGES, resourceTypes: MAIN_FRAME } },
    { id: RULE.LOCAL_ALLOW_BASE, priority: 4, action: ALLOW, condition: { requestDomains: LOCAL_DOMAINS, resourceTypes: MAIN_FRAME } },
    ...LOCAL_REGEXES.map((regexFilter, index) => ({
      id: RULE.LOCAL_ALLOW_BASE + 1 + index,
      priority: 4,
      action: ALLOW,
      condition: { regexFilter, resourceTypes: MAIN_FRAME },
    })),
  );

  const trusted = await trustedEntries();
  const trustedDomains = cleanDomains(trusted.filter((entry) => entry.kind === "domain").map((entry) => entry.value));
  if (trustedDomains.length) {
    rules.push({ id: RULE.TRUSTED_DOMAINS, priority: 2, action: ALLOW, condition: { requestDomains: trustedDomains, resourceTypes: MAIN_FRAME } });
  }
  // Past the regex budget, the most recently trusted pages win.
  trusted
    .filter((entry) => entry.kind === "url" && addressPattern(entry.value).length <= MAX_PAGE_PATTERN)
    .sort((a, b) => (a.trustedAt || 0) - (b.trustedAt || 0))
    .slice(-MAX_TRUSTED_URLS)
    .forEach((entry, index) => {
      rules.push({
        id: RULE.TRUSTED_URL_BASE + index,
        priority: 4,
        action: ALLOW,
        condition: { regexFilter: addressPattern(entry.value), isUrlFilterCaseSensitive: true, resourceTypes: MAIN_FRAME },
      });
    });

  const existing = await chrome.declarativeNetRequest.getDynamicRules();
  const removeRuleIds = existing.map((rule) => rule.id);
  try {
    // One atomic update: no navigation ever sees a partly installed set.
    await chrome.declarativeNetRequest.updateDynamicRules({ removeRuleIds, addRules: [intercept, ...rules] });
    return;
  } catch (error) {
    console.warn("Link Check installs its rules one at a time", error.message);
  }
  // Chrome refused a rule. The intercept rule goes in on its own first, so nothing loads unchecked,
  // then the others one at a time, so one bad rule doesn't cost the rest.
  await chrome.declarativeNetRequest.updateDynamicRules({ removeRuleIds, addRules: [intercept] });
  for (const rule of rules) {
    await chrome.declarativeNetRequest.updateDynamicRules({ addRules: [rule] }).catch((error) => {
      console.warn("Link Check skipped a rule", rule.id, error.message);
    });
  }
}

const installRules = (config) => serial(() => applyRules(config));

const clearRules = () =>
  serial(async () => {
    const existing = await chrome.declarativeNetRequest.getDynamicRules();
    await chrome.declarativeNetRequest.updateDynamicRules({ removeRuleIds: existing.map((rule) => rule.id) });
  });

// ---------- one-time allows ("Open anyway", and safe pages the server didn't trust) ----------

async function scheduleExpiry(allowExpiry) {
  const next = Math.min(...Object.values(allowExpiry));
  if (Number.isFinite(next)) await chrome.alarms.create(EXPIRE_ALARM, { when: next });
}

// "Open anyway" covers exactly that link. A safe page the server didn't trust covers its host (any
// path or port, http or https), so the site's redirects and a form sent again go through; on
// user-content hosts it is still that exact address. Chrome rejects the http-or-https pattern for
// very long hosts, so those keep the link's own scheme.
async function allowPatterns(url, site) {
  const exact = [addressPattern(pageAddress(url))];
  if (!site) return exact;
  const { hostname, protocol } = new URL(url);
  const { config } = await chrome.storage.local.get("config");
  if (await isUserContent(hostname, config)) return exact;
  const rest = `${escapeRegex(hostname)}(:[0-9]+)?([/?#]|$)`;
  return [`^https?://${rest}`, `^${protocol}//${rest}`];
}

// Resolves true once a session rule lets this tab load the link for the next ONE_TIME_MS.
function allowOnce(url, tabId, { site = false } = {}) {
  return serial(async () => {
    if (!Number.isInteger(tabId) || tabId < 0) return false;
    const existing = await chrome.declarativeNetRequest.getSessionRules();
    const id = Math.max(ALLOW_RULE_BASE, ...existing.map((rule) => rule.id + 1));
    for (const regexFilter of await allowPatterns(url, site)) {
      const condition = { regexFilter, isUrlFilterCaseSensitive: true, tabIds: [tabId], resourceTypes: MAIN_FRAME };
      try {
        await chrome.declarativeNetRequest.updateSessionRules({ addRules: [{ id, priority: 5, action: ALLOW, condition }] });
      } catch (error) {
        console.warn("Link Check skipped an allow pattern", error.message);
        continue;
      }
      const { allowExpiry = {} } = await chrome.storage.session.get("allowExpiry");
      allowExpiry[id] = Date.now() + ONE_TIME_MS;
      await chrome.storage.session.set({ allowExpiry });
      await scheduleExpiry(allowExpiry);
      return true;
    }
    return false;
  });
}

function expireAllows() {
  return serial(async () => {
    const { allowExpiry = {} } = await chrome.storage.session.get("allowExpiry");
    const now = Date.now();
    const expired = Object.keys(allowExpiry).filter((id) => allowExpiry[id] <= now);
    if (expired.length) {
      await chrome.declarativeNetRequest.updateSessionRules({ removeRuleIds: expired.map(Number) });
      expired.forEach((id) => delete allowExpiry[id]);
      await chrome.storage.session.set({ allowExpiry });
    }
    await scheduleExpiry(allowExpiry);
  });
}

// ---------- config + boot ----------

// Fetched at startup, when the settings change, and hourly.
async function refreshConfig() {
  const config = await api("/api/v1/config", { timeoutMs: 10000 });
  await chrome.storage.local.set({ config });
  await installRules(config);
  return config;
}

async function boot() {
  const settings = await getSettings();
  if (!settings.serverUrl || !settings.orgKey) {
    await clearRules();
    return { configured: false };
  }
  // Every site is checked from the start: a fresh install (or one whose rules were cleared) gets the
  // intercept rule, and the built-in list of sites where anyone can publish, before the fetch.
  const { config: stored } = await chrome.storage.local.get("config");
  const current = await chrome.declarativeNetRequest.getDynamicRules();
  if (!stored || !current.some((rule) => rule.id === RULE.INTERCEPT_ALL)) await installRules(stored || {});
  try {
    const config = await refreshConfig();
    return { configured: true, organization: config.organization };
  } catch (error) {
    // Keep protecting with the last known config, or before the first one arrives with only the
    // server allowed. Pages then show "Couldn't check this site" instead of loading unchecked.
    const { config } = await chrome.storage.local.get("config");
    await installRules(config || {});
    return { configured: Boolean(config), error: error.message, organization: config?.organization };
  }
}

// ---------- checks ----------

const inflight = new Map();

// One server check per link at a time, shared by every tab that asks.
function runCheck(url, trigger) {
  const key = `${trigger}:${url}`;
  if (inflight.has(key)) return inflight.get(key);
  const promise = (async () => {
    const result = await api("/api/v1/checks", { method: "POST", body: { url, trigger }, timeoutMs: CHECK_TIMEOUT_MS });
    const trusted = result.verdict === "safe" && result.trust === true && (await trust(url, result).catch(() => false));
    return { result, trusted };
  })().finally(() => inflight.delete(key));
  inflight.set(key, promise);
  return promise;
}

// A tab about to open a safe page needs a rule that lets it through, or it would come straight back here.
async function checkForTab(url, trigger, tabId) {
  const { result, trusted } = await runCheck(url, trigger);
  if (trigger !== "navigation" || result.verdict !== "safe") return result;
  return { ...result, allowed: trusted || (await allowOnce(url, tabId, { site: true }).catch(() => false)) };
}

// Only this extension's own pages may ask: check.html as the top frame of a tab (another site can
// frame it, but a framed copy gets no answers), and the options page.
function fromPage(sender, page) {
  if (sender.id !== chrome.runtime.id || typeof sender.url !== "string" || !sender.url.startsWith(page)) return false;
  return /^([?#]|$)/.test(sender.url.slice(page.length));
}
const fromCheckPage = (sender) => fromPage(sender, CHECK_PAGE) && sender.frameId === 0 && Number.isInteger(sender.tab?.id);
const fromOptionsPage = (sender) => fromPage(sender, OPTIONS_PAGE);
const CHECK_PAGE_MESSAGES = ["check", "override", "openInNewTab", "closeTab"];
const OPTIONS_PAGE_MESSAGES = ["connect", "status"];

chrome.runtime.onMessage.addListener((message, sender, sendResponse) => {
  const type = message?.type;
  const permitted = CHECK_PAGE_MESSAGES.includes(type)
    ? fromCheckPage(sender)
    : OPTIONS_PAGE_MESSAGES.includes(type) && fromOptionsPage(sender);
  if (!permitted) return false;
  const respond = (promise) => {
    promise.then(sendResponse, (error) => sendResponse({ error: error.message || String(error) }));
    return true;
  };
  const url = webUrl(message.url);
  switch (type) {
    case "check":
      if (!url) return respond(Promise.reject(new Error("invalid_url")));
      return respond(checkForTab(url, message.trigger === "link" ? "link" : "navigation", sender.tab.id));
    case "override":
      if (!url) return respond(Promise.reject(new Error("invalid_url")));
      return respond(
        (async () => {
          const ok = await allowOnce(url, sender.tab.id);
          if (message.checkId) {
            api(`/api/v1/checks/${encodeURIComponent(message.checkId)}/override`, { method: "POST", timeoutMs: 8000 }).catch(() => null);
          }
          return { ok };
        })(),
      );
    case "closeTab":
      chrome.tabs.remove(sender.tab.id);
      return false;
    case "openInNewTab":
      if (!url) return respond(Promise.reject(new Error("invalid_url")));
      return respond(chrome.tabs.create({ url }).then(() => ({ ok: true })));
    case "connect":
      return respond(boot());
    case "status":
      return respond(
        (async () => {
          const settings = await getSettings();
          const { config } = await chrome.storage.local.get("config");
          return { settings: { ...settings, orgKey: settings.orgKey ? "set" : "" }, organization: config?.organization };
        })(),
      );
    default:
      return false;
  }
});

// ---------- lifecycle ----------

chrome.runtime.onInstalled.addListener(async (details) => {
  chrome.contextMenus.create({ id: "check-link", title: "Check this link with Link Check", contexts: ["link"] });
  chrome.alarms.create("refresh", { periodInMinutes: 60 });
  // Allows from an earlier version don't carry over.
  await serial(async () => {
    const old = await chrome.declarativeNetRequest.getSessionRules();
    await chrome.declarativeNetRequest.updateSessionRules({ removeRuleIds: old.map((rule) => rule.id) });
    await chrome.storage.session.remove("allowExpiry");
  });
  const state = await boot();
  // Managed installs are set up by IT, so the employee isn't shown the settings page. Chrome hands a
  // force-installed extension its policy a couple of seconds after installing it, so wait for it first.
  if (details.reason !== "install" || state.configured || (await managedWithin(10000))) return;
  // Someone may have opened the settings and connected it in the meantime.
  const { orgKey } = await getSettings();
  if (!orgKey) chrome.runtime.openOptionsPage();
});

async function managedWithin(ms) {
  const end = Date.now() + ms;
  for (;;) {
    const { managed } = await getSettings();
    if (managed || Date.now() >= end) return managed;
    await new Promise((resolve) => setTimeout(resolve, 500));
  }
}

chrome.runtime.onStartup.addListener(() => {
  chrome.alarms.create("refresh", { periodInMinutes: 60 });
  boot();
});

chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === "refresh") boot();
  if (alarm.name === EXPIRE_ALARM) expireAllows();
});

chrome.storage.onChanged.addListener((_changes, area) => {
  if (area === "managed") boot();
});

chrome.action.onClicked.addListener(() => chrome.runtime.openOptionsPage());

chrome.contextMenus.onClicked.addListener((info) => {
  if (info.menuItemId !== "check-link" || !/^https?:/i.test(info.linkUrl || "")) return;
  chrome.windows.create({
    url: `${chrome.runtime.getURL("check.html")}?mode=report#${info.linkUrl}`,
    type: "popup",
    width: 500,
    height: 660,
  });
});
