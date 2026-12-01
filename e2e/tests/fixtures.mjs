import { test as base, expect, chromium } from "@playwright/test";
import { execFileSync } from "node:child_process";
import crypto from "node:crypto";
import path from "node:path";

// The stack e2e/run.sh starts: the api and sandbox containers, the local Supabase, the fake sites
// (e2e/sites/server.mjs) and the dashboard (e2e/sites/dashboard.mjs).
const EXTENSION = path.resolve(import.meta.dirname, "../../extension");
export const SERVER = "http://localhost:3000";
export const DASHBOARD = "http://127.0.0.1:8765";
const SUPABASE_URL = process.env.E2E_SUPABASE_URL;
const SUPABASE_KEY = process.env.E2E_SUPABASE_PUBLISHABLE_KEY;
const LOG_URL = "http://127.0.0.1:8081/log";
export const VERDICT = { timeout: 80_000 }; // the check page's own limit

export const LOGIN = "m365-login.secure-docs.test"; // a fake Microsoft sign-in that sends passwords elsewhere
export const HARMLESS = "harmless-recipes.test";
export const DOWNLOAD = "auto-download.test"; // starts downloading a zip as soon as it opens
export const PRIVATE = "private-net.test"; // the sandbox can't reach it, so it comes back suspicious
export const SITE = (host, pathname = "/") => `http://${host}:8080${pathname}`;

// Each test browser adds "LinkCheckE2E/<id>" to its user agent, so the request log tells its requests
// apart from the sandbox's and from other test browsers'.
const EMPLOYEE = "LinkCheckE2E/";
const USER_AGENT = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/156.0.0.0 Safari/537.36";
// Chrome only preloads from and to secure origins; these stand in for https sites in test 1.
const PRELOAD_ORIGINS = ["news.acme-corp.test", "events.acme-corp.test", "spring-sale.test"].map((host) => new URL(SITE(host)).origin);

// Chrome for Testing: branded Chrome no longer loads an unpacked extension from the command line.
export const BROWSER = process.env.CHROMIUM_PATH ? { executablePath: process.env.CHROMIUM_PATH } : { channel: "chromium" };

// A fresh marker for a test's addresses: no other test or earlier run uses the same links.
export const marker = () => `${Date.now().toString(36)}${crypto.randomBytes(3).toString("hex")}`;

const siteLog = async () => (await fetch(LOG_URL)).json();

// The sandbox's requests for these addresses: every request that didn't come from a test browser.
export async function sandboxRequests(host, mark) {
  return (await siteLog()).filter((entry) => entry.host === host && entry.path.includes(mark) && !entry.ua.includes(EMPLOYEE));
}

export async function launchWithExtension() {
  const id = crypto.randomBytes(4).toString("hex");
  const context = await chromium.launchPersistentContext("", {
    ...BROWSER,
    headless: true,
    args: [
      `--disable-extensions-except=${EXTENSION}`,
      `--load-extension=${EXTENSION}`,
      "--host-resolver-rules=MAP *.test 127.0.0.1",
      `--user-agent=${USER_AGENT} ${EMPLOYEE}${id}`,
      `--unsafely-treat-insecure-origin-as-secure=${PRELOAD_ORIGINS.join(",")}`,
    ],
  });
  const isOurs = (worker) => worker.url().startsWith("chrome-extension://");
  const worker = context.serviceWorkers().find(isOurs) || (await context.waitForEvent("serviceworker", { predicate: isOurs }));
  const extensionId = worker.url().split("/")[2];
  return {
    context,
    extensionId,
    label: `E2E ${id}`, // the device name the dashboard shows
    // This browser's requests to a host, only those for these addresses when given a marker.
    employeeRequests: async (host, mark = "") =>
      (await siteLog()).filter((entry) => entry.host === host && entry.path.includes(mark) && entry.ua.includes(`${EMPLOYEE}${id}`)),
    // Runs code in the extension's background worker (Chrome may have restarted it since launch).
    inWorker: async (fn, arg) => {
      const current = context.serviceWorkers().find((w) => w.url().startsWith(`chrome-extension://${extensionId}/`));
      return (current || (await context.waitForEvent("serviceworker"))).evaluate(fn, arg);
    },
  };
}

// Connects through the options page, as an employee would.
export async function connectExtension(ext, orgKey = process.env.ORG_KEY) {
  const page = await ext.context.newPage();
  try {
    await page.goto(`chrome-extension://${ext.extensionId}/options.html`);
    await page.fill("#serverUrl", SERVER);
    await page.fill("#orgKey", orgKey);
    await page.fill("#deviceLabel", ext.label);
    await page.click("#save");
    await expect(page.locator("#message")).toContainText("Connected to", { timeout: 35_000 });
  } finally {
    await page.close();
  }
}

// A browser with the extension, connected to the test company (made by script/e2e_seed.rb).
export const test = base.extend({
  ext: [
    async ({}, use) => {
      const ext = await launchWithExtension();
      try {
        await connectExtension(ext);
        await use(ext);
      } finally {
        await ext.context.close();
      }
    },
    { timeout: 60_000 },
  ],
});

// Starts a navigation like a typed address. The extension sends untrusted ones to its check page,
// so there's no load event to wait for.
export async function open(page, url) {
  await page.goto(url, { waitUntil: "commit" }).catch(() => {});
}

export const isCheckPage = (url) => /^chrome-extension:\/\/[^/]+\/check\.html/.test(url);

// Every main-frame address a tab shows, in order, including the check page.
export function mainFrameLog(page) {
  const urls = [];
  page.on("framenavigated", (frame) => {
    if (frame === page.mainFrame()) urls.push(frame.url());
  });
  return urls;
}

// The check page's answer once it has one: safe, suspicious, dangerous or error.
export async function verdictOf(page) {
  const card = page.locator("#card");
  await expect(card).toHaveAttribute("data-state", /^(?!checking$)/, VERDICT);
  return card.getAttribute("data-state");
}

// The company admin from script/e2e_seed.rb, signed in to the local Supabase like the dashboard does.
export async function adminSession() {
  const response = await fetch(`${SUPABASE_URL}/auth/v1/token?grant_type=password`, {
    method: "POST",
    headers: { apikey: SUPABASE_KEY, "Content-Type": "application/json" },
    body: JSON.stringify({ email: process.env.ADMIN_EMAIL, password: process.env.ADMIN_PASSWORD }),
  });
  const { access_token: token } = await response.json();
  if (!token) throw new Error(`The test admin couldn't sign in: HTTP ${response.status}`);
  return {
    // The company's checks, read straight from Supabase as the dashboard reads them (PostgREST query).
    checks: async (query) => {
      const reply = await fetch(`${SUPABASE_URL}/rest/v1/checks?${query}`, { headers: { apikey: SUPABASE_KEY, Authorization: `Bearer ${token}` } });
      if (!reply.ok) throw new Error(`Reading checks failed: HTTP ${reply.status}`);
      return reply.json();
    },
    // Saves Settings through the api, as the dashboard's Settings page does.
    saveSettings: async (changes) => {
      const reply = await fetch(`${SERVER}/admin/settings`, {
        method: "PATCH",
        headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
        body: JSON.stringify(changes),
      });
      if (!reply.ok) throw new Error(`Saving settings failed: HTTP ${reply.status}`);
    },
  };
}

// The compose.e2e.yml containers, stopped and started by name: no compose file or environment needed.
export const API_CONTAINER = "linkcheck-e2e-api";
export const SANDBOX_CONTAINER = "linkcheck-e2e-sandbox";
const docker = (...args) => execFileSync("docker", args, { encoding: "utf8", stdio: "pipe" }).trim();

export const stopContainer = (name) => docker("stop", name);

export async function startContainer(name) {
  docker("start", name);
  for (let second = 0; second < 120; second++) {
    if (docker("inspect", "--format", "{{.State.Health.Status}}", name) === "healthy") return;
    await new Promise((resolve) => setTimeout(resolve, 1000));
  }
  throw new Error(`${name} didn't become healthy within 2 minutes`);
}

export { expect };
