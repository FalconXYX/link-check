import {
  test,
  expect,
  open,
  verdictOf,
  marker,
  adminSession,
  stopContainer,
  startContainer,
  API_CONTAINER,
  SANDBOX_CONTAINER,
  SITE,
  LOGIN,
  HARMLESS,
} from "./fixtures.mjs";

// Breaks real services and the test company's Gemini key, so its group runs alone. Each part puts
// things back, whatever happened.
test("8. failures: a rejected Gemini key, the sandbox stopped, the api stopped", async ({ ext }) => {
  test.setTimeout(480_000);

  // Google rejects the company's Gemini key: the Ruby rules still give a verdict.
  const admin = await adminSession();
  await admin.saveSettings({ gemini_api_key: "rejected-by-google-e2e" });
  try {
    const tab = await ext.context.newPage();
    await open(tab, SITE(LOGIN, `/?m=${marker()}`));
    expect(await verdictOf(tab)).toBe("suspicious");
    await expect(tab.locator("#reasons")).toContainText("Sends what you type to another site");
  } finally {
    await admin.saveSettings({ gemini_api_key: process.env.GEMINI_API_KEY });
  }

  // The sandbox is down: the link comes back suspicious, saying why.
  stopContainer(SANDBOX_CONTAINER);
  try {
    const m = marker();
    const tab = await ext.context.newPage();
    await open(tab, SITE(HARMLESS, `/?m=${m}`));
    expect(await verdictOf(tab)).toBe("suspicious");
    await expect(tab.locator("#reasons")).toContainText("the sandbox isn't responding");
    expect(await ext.employeeRequests(HARMLESS, m)).toEqual([]);
  } finally {
    await startContainer(SANDBOX_CONTAINER);
  }

  // The api is down: the person can go back, or open the site anyway.
  stopContainer(API_CONTAINER);
  try {
    const m = marker();
    const tab = await ext.context.newPage();
    await open(tab, SITE(HARMLESS, `/?m=${m}`));
    expect(await verdictOf(tab)).toBe("error");
    await expect(tab.locator("#title")).toHaveText("Couldn't check this site");
    await expect(tab.locator("#actions button:visible")).toHaveText(["Go back", "Open anyway"]);
    expect(await ext.employeeRequests(HARMLESS, m)).toEqual([]);
  } finally {
    await startContainer(API_CONTAINER);
  }
});
