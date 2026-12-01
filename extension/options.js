const el = (id) => document.getElementById(id);

function say(text, ok) {
  const message = el("message");
  message.textContent = text;
  message.className = `message ${ok ? "ok" : "fail"}`;
  message.hidden = false;
}

const failures = {
  not_configured: "Enter both the server address and the organization key.",
  bad_key: "The server rejected this organization key. Copy it again from the dashboard's Settings page.",
  unreachable: "Couldn't reach that server. Check the address.",
  timeout: "The server took too long to answer. Try again.",
};

async function load() {
  const status = await chrome.runtime.sendMessage({ type: "status" }).catch(() => null);
  const local = await chrome.storage.local.get(["serverUrl", "deviceLabel"]);
  const settings = status?.settings || {};
  // The worker can take a couple of seconds to answer, so what the person typed meanwhile stays,
  // unless IT manages these settings.
  const fill = (id, value) => {
    if (settings.managed || !el(id).value) el(id).value = value;
  };
  fill("serverUrl", settings.serverUrl || local.serverUrl || "");
  fill("deviceLabel", settings.deviceLabel || local.deviceLabel || "");
  if (settings.managed) {
    ["serverUrl", "orgKey", "deviceLabel"].forEach((id) => (el(id).readOnly = true));
    el("orgKey").value = "••••••••••••";
    el("intro").textContent = "Your IT team manages these settings.";
    el("save").hidden = true;
  }
  if (status?.organization) say(`Connected to ${status.organization}. Unfamiliar links are checked before they open.`, true);
}

el("form").addEventListener("submit", async (event) => {
  event.preventDefault();
  el("save").disabled = true;
  await chrome.storage.local.set({
    serverUrl: el("serverUrl").value.trim(),
    orgKey: el("orgKey").value.trim(),
    deviceLabel: el("deviceLabel").value.trim(),
  });
  const state = await Promise.race([
    chrome.runtime.sendMessage({ type: "connect" }).catch(() => ({ error: "timeout" })),
    new Promise((resolve) => setTimeout(() => resolve({ error: "timeout" }), 30000)),
  ]);
  el("save").disabled = false;
  if (state?.configured && !state.error) {
    say(`Connected to ${state.organization}. Unfamiliar links are checked before they open.`, true);
  } else {
    say(failures[state?.error] || `Couldn't connect (${state?.error || "unknown error"}).`, false);
  }
});

load();
