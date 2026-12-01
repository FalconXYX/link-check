import { test, expect, open, verdictOf, marker, SERVER, SITE, LOGIN } from "./fixtures.mjs";

test("7. one unknown link in two tabs at once gives both a verdict, and so does a check while the daily job runs", async ({ ext }) => {
  test.setTimeout(240_000);
  const url = SITE(LOGIN, `/?m=${marker()}`);
  const tabs = [await ext.context.newPage(), await ext.context.newPage()];
  await Promise.all(tabs.map((tab) => open(tab, url)));
  const [first, second] = await Promise.all(tabs.map(verdictOf));
  expect(first).toMatch(/^(suspicious|dangerous)$/);
  expect(second).toBe(first);

  // The daily job (30-day cleanup, then the phishing list refresh), as Vercel's cron calls it.
  let jobDone = false;
  const job = fetch(`${SERVER}/cron/daily`, { headers: { Authorization: `Bearer ${process.env.CRON_SECRET}` } }).finally(() => (jobDone = true));
  await new Promise((resolve) => setTimeout(resolve, 1_000));
  const during = await ext.context.newPage();
  await open(during, SITE(LOGIN, `/?m=${marker()}`));
  const checkedDuringJob = !jobDone;
  expect(await verdictOf(during)).toMatch(/^(suspicious|dangerous)$/);
  const reply = await job;
  expect(reply.status, await reply.text()).toBe(200);
  expect(checkedDuringJob, "the daily job ended before the check began").toBe(true);
});
