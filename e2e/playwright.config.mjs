import { defineConfig } from "@playwright/test";

// e2e/run.sh runs groups A and B together, then C on its own: test 8 stops services and changes the
// test company's Gemini key. Each run keeps its results in its own folder, so --last-failed works per
// group. A plain `npx playwright test` keeps C after the others through project dependencies.
const group = process.env.E2E_GROUP;

export default defineConfig({
  testDir: "./tests",
  timeout: 120_000,
  expect: { timeout: 15_000 },
  fullyParallel: true,
  workers: 7,
  reporter: "dot",
  outputDir: `results/${group || "all"}`,
  projects: [
    { name: "A", testMatch: /protection\.spec\.mjs$/ },
    { name: "B", testMatch: /(dashboard|busy)\.spec\.mjs$/ },
    { name: "C", testMatch: /failures\.spec\.mjs$/, ...(group ? {} : { dependencies: ["A", "B"] }) },
  ],
});
