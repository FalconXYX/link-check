import {
  test,
  expect,
  open,
  verdictOf,
  isCheckPage,
  mainFrameLog,
  marker,
  sandboxRequests,
  adminSession,
  SITE,
  VERDICT,
  LOGIN,
  HARMLESS,
  DOWNLOAD,
  PRIVATE,
} from "./fixtures.mjs";

// Where a navigation to this host ended up: the site itself, or the check page's answer.
async function outcome(page, host) {
  if (isCheckPage(page.url())) return (await page.locator("#card").getAttribute("data-state", { timeout: 1_000 }).catch(() => null)) || "checking";
  return URL.canParse(page.url()) && new URL(page.url()).hostname === host ? "opened" : "checking";
}

// The sandbox opened these addresses, and this browser sent them nothing until it had.
async function heldBack(ext, host, mark) {
  const sandbox = await sandboxRequests(host, mark);
  expect(sandbox.length, `the sandbox never opened ${host}`).toBeGreaterThan(0);
  const opened = Math.max(...sandbox.map((entry) => entry.at));
  expect((await ext.employeeRequests(host, mark)).filter((entry) => entry.at < opened), `${host} was contacted before its verdict`).toEqual([]);
}

test("1. no request reaches an untrusted site before its verdict", async ({ ext }) => {
  test.setTimeout(300_000);

  // Opens a fresh tab, starts a navigation there, and checks the outcome once the tab has an answer.
  async function navigate(host, start) {
    const mark = marker();
    const tab = await ext.context.newPage();
    await start(tab, mark);
    await expect.poll(() => outcome(tab, host), VERDICT).not.toBe("checking");
    await heldBack(ext, host, mark);
    return mark;
  }
  const fromIntranet = (id) => async (tab, mark) => {
    await tab.goto(SITE("home.acme-corp.test", `/?m=${mark}`));
    await tab.click(id);
  };

  await navigate(LOGIN, fromIntranet("#phish")); // a link click
  await navigate(LOGIN, (tab, mark) => open(tab, SITE(LOGIN, `/?m=${mark}`))); // a typed address
  // The company's short link (a trusted page) answers with a redirect to the untrusted site.
  const redirected = await navigate(LOGIN, fromIntranet("#redirect"));
  expect((await ext.employeeRequests("go.acme-corp.test", redirected)).length, "the short link wasn't opened").toBeGreaterThan(0);

  // Speculation rules: Chrome does prefetch the allowed company page, so this browser really preloads,
  // but never the untrusted site. Then the person clicks through to it.
  await navigate("spring-sale.test", async (tab, mark) => {
    await tab.goto(SITE("news.acme-corp.test", `/?m=${mark}`));
    const prefetched = async () => (await ext.employeeRequests("events.acme-corp.test", mark)).filter((entry) => entry.purpose.includes("prefetch"));
    await expect.poll(async () => (await prefetched()).length, { message: "Chrome didn't preload the allowed page" }).toBeGreaterThan(0);
    await tab.waitForTimeout(2_000); // time for the other prefetch, had it been let through
    await tab.click("#sale");
  });
});

test("2. a fake Microsoft login is blocked with only Go back, and an auto-download never downloads", async ({ ext }) => {
  const m = marker();
  const login = await ext.context.newPage();
  const invoice = await ext.context.newPage();
  const downloads = [];
  for (const tab of [login, invoice]) tab.on("download", (download) => downloads.push(download.suggestedFilename()));
  await Promise.all([open(login, SITE(LOGIN, `/?m=${m}`)), open(invoice, SITE(DOWNLOAD, `/?m=${m}`))]);

  expect(await verdictOf(login), "the fake login wasn't blocked: did Gemini answer, or was its rate limit hit?").toBe("dangerous");
  await expect(login.locator("#actions button:visible")).toHaveText(["Go back"]);
  expect(await ext.employeeRequests(LOGIN, m)).toEqual([]);
  expect((await sandboxRequests(LOGIN, m)).length).toBeGreaterThan(0);

  expect(await verdictOf(invoice)).toBe("dangerous");
  await expect(invoice.locator("#reasons")).toContainText("invoice.zip");
  expect(await ext.employeeRequests(DOWNLOAD)).toEqual([]);
  expect(downloads).toEqual([]);
});

test("3. a harmless page on an unknown domain is safe and opens, and opening it again skips the check", async ({ ext }) => {
  const m = marker();
  const tab = await ext.context.newPage();
  const shown = mainFrameLog(tab);
  await tab.goto(SITE("home.acme-corp.test", `/?m=${m}`));
  const clicked = Date.now();
  await tab.click("#safe");
  await tab.waitForURL((url) => url.hostname === HARMLESS, { waitUntil: "load", ...VERDICT });
  console.log(`3. the harmless page loaded ${Date.now() - clicked} ms after the click`);
  await expect(tab).toHaveTitle(/Weeknight Lentil Soup/);
  expect(shown.some(isCheckPage)).toBe(true);
  await heldBack(ext, HARMLESS, m);

  // Trusted for 7 days now: it opens directly, in any tab, with no check page and no sandbox visit.
  const again = marker();
  const second = await ext.context.newPage();
  const secondShown = mainFrameLog(second);
  await open(second, SITE(HARMLESS, `/?m=${again}`));
  await expect(second).toHaveTitle(/Weeknight Lentil Soup/);
  expect(secondShown.filter(isCheckPage), "the second visit went through a check: did Gemini answer the first one?").toEqual([]);
  expect(await sandboxRequests(HARMLESS, again)).toEqual([]);
});

test("4. Open anyway on a suspicious page opens that link once and is recorded", async ({ ext }) => {
  const m = marker();
  const tab = await ext.context.newPage();
  await open(tab, SITE(PRIVATE, `/?m=${m}`));
  expect(await verdictOf(tab)).toBe("suspicious");
  await expect(tab.locator("#actions button:visible")).toHaveText(["Go back", "Open anyway"]);
  await tab.click("#open");
  await expect(tab).toHaveTitle("Staff noticeboard");

  const admin = await adminSession();
  const overridden = async () => (await admin.checks(`select=overridden_at&url=like.*${m}*`)).map((check) => Boolean(check.overridden_at));
  await expect.poll(overridden, { message: "the check didn't record Open anyway" }).toEqual([true]);

  // Only that link: the next page on the site goes through a check again.
  const next = SITE(PRIVATE, `/rota?m=${m}`);
  await open(tab, next);
  await expect.poll(() => isCheckPage(tab.url()) && tab.url().endsWith(`#${next}`), { message: "the next page wasn't checked" }).toBe(true);
  expect((await ext.employeeRequests(PRIVATE, m)).map((entry) => entry.path)).not.toContain(`/rota?m=${m}`);
});

test("5. right-click Check this link shows the verdict without opening the link", async ({ ext }) => {
  // Playwright can't click Chrome's own menus: the item is checked to be there, then the test opens
  // the page it opens.
  const registered = await ext.inWorker(
    () => new Promise((resolve) => chrome.contextMenus.update("check-link", {}, () => resolve(!chrome.runtime.lastError))),
  );
  expect(registered, "the right-click item is missing").toBe(true);

  const m = marker();
  const link = SITE(HARMLESS, `/?m=${m}`);
  const report = await ext.context.newPage();
  await report.goto(`chrome-extension://${ext.extensionId}/check.html?mode=report#${link}`);
  expect(await verdictOf(report)).toBe("safe");
  await expect(report.locator("#open-link")).toBeVisible();
  expect(isCheckPage(report.url())).toBe(true);
  expect((await sandboxRequests(HARMLESS, m)).length).toBeGreaterThan(0);
  expect(await ext.employeeRequests(HARMLESS, m)).toEqual([]);
});
