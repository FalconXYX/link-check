// The "Checking…" page. A declarativeNetRequest rule sends untrusted navigations here,
// with the original URL in the fragment, before any request reaches the site.
// In report mode (right-click → Check this link) it shows the verdict without navigating.
// A form sent to an unchecked site is checked like any other navigation: once the site is
// cleared it opens with a normal GET, and the person sends the form again.

const params = new URLSearchParams(location.search);
const mode = params.get("mode") === "report" ? "report" : "navigate";
const target = decodeTarget(location.hash.slice(1));

const el = (id) => document.getElementById(id);
const card = el("card");
const checkingLead = el("lead").textContent;

// User info is dropped (http://user:pw@host/x becomes http://host/x), so the check, the allow
// rules and the navigation all use the same address.
function decodeTarget(raw) {
  try {
    const url = new URL(raw);
    if (!/^https?:$/.test(url.protocol)) return null;
    url.username = "";
    url.password = "";
    return url.href;
  } catch (_) {
    return null;
  }
}

// A message to the background worker that always settles: errors and slow replies become { error }.
async function askBackground(message, timeoutMs) {
  const timeout = new Promise((resolve) => setTimeout(() => resolve({ error: "timeout" }), timeoutMs));
  const reply = chrome.runtime.sendMessage(message).catch(() => ({ error: "unreachable" }));
  return Promise.race([reply, timeout]);
}

function show(id, visible = true) {
  el(id).hidden = !visible;
}

function setState(state, title, lead) {
  card.dataset.state = state;
  el("title").textContent = title;
  el("lead").textContent = lead;
  show("spinner", state === "checking");
}

function renderReasons(reasons = []) {
  const list = el("reasons");
  list.replaceChildren();
  reasons.forEach((reason) => {
    const item = document.createElement("li");
    const text = document.createElement("span");
    text.textContent = reason.text;
    item.append(text);
    if (typeof reason.probability === "number") {
      const chip = document.createElement("span");
      chip.className = "chip";
      chip.textContent = `${Math.round(reason.probability * 100)}%`;
      item.append(chip);
    }
    list.append(item);
  });
  show("reasons", reasons.length > 0);
}

function goBack() {
  if (history.length > 1) history.back();
  else chrome.runtime.sendMessage({ type: "closeTab" });
}

function showActions({ retry = false, back = false, open = false, openLink = false, close = false }) {
  show("retry", retry);
  show("back", back);
  show("open", open);
  show("open-link", openLink);
  show("close", close);
  show("actions", retry || back || open || openLink || close);
}

function errorLead(code) {
  if (code === "not_configured") return "Link Check isn't connected to your company yet. Open its settings to connect.";
  if (code === "bad_key") return "Your company's Link Check key was rejected. Ask your IT team for the current key.";
  return "The Link Check server didn't respond, so this site hasn't been checked.";
}

// Every failure is the same choice: go back, or open the site unchecked.
function showFailure(lead) {
  setState("error", "Couldn't check this site", lead);
  showActions(mode === "report" ? { close: true } : { back: true, open: Boolean(target) });
  el("open").onclick = () => openAnyway(null);
}

async function run() {
  if (!target) {
    showFailure("Only http and https links can be checked.");
    return;
  }

  const host = new URL(target).hostname;
  el("host").textContent = host;
  document.title = `Checking ${host} · Link Check`;
  const lead = mode === "report" ? "Opening it in a secure sandbox. Nothing is loaded in your browser." : checkingLead;
  setState("checking", "Checking this link", lead);
  renderReasons([]);
  showActions({});

  // Longer than the background worker's own limit, so its error comes through.
  const result = await askBackground({ type: "check", url: target, trigger: mode === "report" ? "link" : "navigation" }, 80000);

  if (!result || result.error) {
    showFailure(errorLead(result?.error));
    return;
  }

  document.title = `${host} · Link Check`;
  renderReasons(result.reasons);

  if (result.verdict === "safe") {
    if (mode === "report") {
      setState("safe", "Looks safe", "Nothing suspicious was found when the sandbox opened this link.");
      showActions({ openLink: true, close: true });
      return;
    }
    // Without a rule letting this tab through, opening the site would land back here.
    if (result.allowed === false) {
      setState("safe", "Looks safe", "Try again to open it.");
      showActions({ retry: true, back: true });
      return;
    }
    setState("safe", "Looks safe", "Opening the site…");
    location.replace(target);
    return;
  }

  if (result.verdict === "suspicious") {
    setState("suspicious", "This site looks suspicious", "Only continue if you trust it and expected this link.");
    showActions(mode === "report" ? { close: true } : { back: true, open: true });
    el("open").onclick = () => openAnyway(result.id);
    return;
  }

  setState("dangerous", "This site was blocked", "It's very likely a phishing or malware page. Your browser never opened it.");
  showActions(mode === "report" ? { close: true } : { back: true });
}

// Lets this one link through once in this tab; the next page is checked again.
async function openAnyway(checkId) {
  el("open").disabled = true;
  await askBackground({ type: "override", url: target, checkId }, 10000);
  location.replace(target);
}

// A copy framed by another page does nothing: checks and overrides belong to the tab itself.
if (window.top === window) {
  el("retry").onclick = () => run();
  el("back").onclick = goBack;
  el("close").onclick = () => window.close();
  el("open-link").onclick = async () => {
    await askBackground({ type: "openInNewTab", url: target }, 10000);
    window.close();
  };
  run();
}
