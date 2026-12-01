// The company's settings, saved through the Link Check API, and what it takes to install the extension.
import { api, busy, config, requireOrganization, say, showCompany, showLoadError, UNREACHABLE } from "./app.js";

const field = (id) => document.getElementById(id);
const form = field("settings-form");
const message = field("save-message");

// Chrome and Edge policies that install Link Check, connect it to this company and turn off preloading.
function installPolicy(apiKey) {
  const policy = {
    ExtensionInstallForcelist: [`${config.extensionId};${config.updateUrl}`],
    NetworkPredictionOptions: 2,
    "3rdparty": { extensions: { [config.extensionId]: { serverUrl: config.apiUrl, orgKey: apiKey } } },
  };
  return JSON.stringify(policy, null, 2);
}

function fill(organization) {
  field("company-name").value = organization.name;
  field("protected-domains").value = organization.protected_domains || "";
  field("allowlist").value = organization.allowlist || "";
  field("gemini-key").value = "";
  field("gemini-key").placeholder = organization.gemini_key_set ? "Saved. Paste a new key to replace it." : "Paste your key";
  field("org-key").value = organization.api_key;
  const policy = installPolicy(organization.api_key);
  field("policy").value = policy;
  field("policy").rows = policy.split("\n").length;
}

// Copies a field's text and says so on the button for a moment. Where the browser refuses, the
// text is left selected for copying by hand.
async function copy(button) {
  const source = field(button.dataset.copy);
  let copied = true;
  try {
    await navigator.clipboard.writeText(source.value);
  } catch {
    source.select();
    copied = document.execCommand("copy");
  }
  if (!copied) return;
  button.textContent = "Copied";
  setTimeout(() => (button.textContent = "Copy"), 1500);
}

form.addEventListener("submit", async (event) => {
  event.preventDefault();
  message.hidden = true;
  const done = busy(field("save"), "Saving…");
  const changes = {
    name: field("company-name").value.trim(),
    protected_domains: field("protected-domains").value,
    allowlist: field("allowlist").value,
  };
  // A blank key field keeps the saved key.
  const key = field("gemini-key").value.trim();
  if (key) changes.gemini_api_key = key;
  try {
    const { status, body } = await api("PATCH", "/admin/settings", changes);
    if (status === 200) {
      fill(body.organization);
      showCompany(body.organization.name);
      say(message, "ok", "Settings saved.", body.notes || []);
    } else {
      say(message, "error", body.messages?.join(" ") || "Couldn't save your settings. Try again.");
    }
  } catch {
    say(message, "error", UNREACHABLE);
  }
  done();
});

// The confirmation describes what was saved, so it goes once the form changes again.
form.addEventListener("input", () => {
  if (message.classList.contains("ok")) message.hidden = true;
});

for (const button of document.querySelectorAll("[data-copy]")) button.addEventListener("click", () => copy(button));

async function main() {
  const [, settings] = await Promise.all([requireOrganization(), api("GET", "/admin/settings")]);
  if (settings.status === 404) return location.replace("index.html");
  if (settings.status !== 200) throw new Error(`Settings answered ${settings.status}`);
  fill(settings.body.organization);
  field("download").href = config.crxUrl;
  field("content").removeAttribute("aria-busy");
  field("loading").hidden = true;
  field("settings").hidden = false;
}

main().catch(() => showLoadError(field("content"), "Couldn't load your settings."));
