import { chromium } from "@playwright/test";
import { test, expect, open, verdictOf, marker, launchWithExtension, connectExtension, BROWSER, DASHBOARD, SITE, LOGIN } from "./fixtures.mjs";

test("6. the dashboard: a new company's live list survives a reload, shows a check's details, and keeps Settings", async () => {
  test.setTimeout(240_000);
  const browser = await chromium.launch(BROWSER);
  const ext = await launchWithExtension();
  try {
    const admin = await browser.newPage();
    const id = marker();
    const nav = (name) => admin.getByRole("navigation").getByRole("link", { name, exact: true });

    // A new admin creates an account and a company.
    await admin.goto(`${DASHBOARD}/`);
    await admin.getByRole("link", { name: "Create an account" }).click();
    const form = admin.locator("#create-form");
    await form.getByLabel("Company name").fill(`Globex ${id}`);
    await form.getByLabel("Work email").fill(`admin-${id}@globex.test`);
    await form.getByLabel("Password").fill(`password-${id}`);
    await form.getByRole("button", { name: "Create account" }).click();
    await expect(admin).toHaveURL(/\/checks\.html$/);

    // The company's key from Settings goes into the extension's options.
    await nav("Settings").click();
    const orgKey = admin.getByLabel("Organization key");
    await expect(orgKey).not.toHaveValue("");
    await connectExtension(ext, await orgKey.inputValue());

    // With the checks page open, a check shows up by itself, and stays after a reload.
    await nav("Checks").click();
    await expect(admin.getByText("No checks yet")).toBeVisible();
    const tab = await ext.context.newPage();
    await open(tab, SITE(LOGIN, `/?m=${id}`));
    await verdictOf(tab);
    const row = admin.locator("a.row", { hasText: LOGIN });
    await expect(row).toBeVisible();
    await expect(row).toContainText(ext.label);
    await admin.reload();
    await expect(row).toBeVisible();

    // The check's own page: the sandbox's screenshot and the reasons.
    await row.click();
    await expect(admin).toHaveURL(/\/check\.html\?id=\d+$/);
    const screenshot = admin.getByRole("img", { name: `Screenshot of ${LOGIN} in the sandbox` });
    const loaded = () => screenshot.evaluate((img) => img.complete && img.naturalWidth > 0, null, { timeout: 1_000 }).catch(() => false);
    await expect.poll(loaded, { message: "the screenshot didn't load" }).toBe(true);
    await expect(admin.locator(".reasons")).toContainText("Sends what you type to another site");

    // A Settings save stays after a reload.
    await nav("Settings").click();
    const allowlist = admin.getByLabel("Always allowed sites");
    await expect(orgKey).not.toHaveValue(""); // loaded
    await allowlist.fill("partner-portal.test");
    await admin.getByRole("button", { name: "Save settings" }).click();
    await expect(admin.getByText("Settings saved.")).toBeVisible();
    await admin.reload();
    await expect(allowlist).toHaveValue(/partner-portal\.test/);
  } finally {
    await ext.context.close();
    await browser.close();
  }
});
