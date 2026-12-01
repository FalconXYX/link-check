# Link Check

Checks unfamiliar links in a company's browsers before they open: a sandboxed browser on the server visits each one first, and the employee's browser loads it only if it's safe.

Live at **https://parthjain.ca/link-check/**.

---

## The Idea

A phishing page can do harm the moment a browser loads it, so judging a page after it opens is too late. Link Check is a Chrome and Edge extension that a company installs for its staff: it holds back every unfamiliar link, has a sandboxed Chromium on the server open it, and lets the page load only after that visit and one Gemini Decisions API call find it safe.

---

## Quick Start

**Test locally** (Docker, the Supabase CLI, Node.js, and Chrome or Chromium):

```bash
supabase start                                                  # local Postgres, Auth, Storage and Realtime
docker compose -f compose.dev.yml run --rm web bin/rails test   # unit tests: rules, URL facts, the check pipeline and the APIs
e2e/run.sh                                                      # end to end: Chromium with the extension, the API, the sandbox, Gemini and the dashboard
CHROMIUM_PATH=/path/to/chrome bin/pack-extension                # signs extension/ into docs/extension/ for Pages to serve
```

`e2e/run.sh` takes `GEMINI_API_KEY` and the server secrets from `.env` ([Configuration](#configuration)) and needs ports 3000, 8080, 8081 and 8765 free.

The API deploys with `vercel deploy --prod` from the repo root and the sandbox with the same command in `sandbox/`; GitHub Pages serves `docs/` from `main` ([Hosting](#hosting)).

---

## What It Does

1. **Holds back** every unfamiliar link before the browser sends a single request. Clicks, typed addresses, redirects and forms sent to an unchecked site all go to the extension's "Checking…" page instead.
2. **Opens** the link in a sandboxed Chromium on the server, which records a screenshot, the page text, the redirects, login and card fields, where forms send their data, and any download attempt.
3. **Judges** the page with one Gemini Decisions API call: which brand it imitates, whether it asks for a login or payment, fakes a "verify you're human" step, pushes a download, addresses AI scanners or shows only a blank or bot-check page, and how likely it is to be phishing. Facts a page can't fake count too: the phishing feed, the domain's age, lookalike domains, punycode and bare IP addresses.
4. **Decides** in seconds. Safe sites open and are trusted for 7 days, suspicious ones show the reasons with Go back and Open anyway, and dangerous ones offer only Go back and never load.
5. **Checks** a link without opening it, from the right-click menu.
6. **Shows** admins the latest checks live, each with its screenshot, redirects and reasons with their probabilities. Settings holds the allowlist, the company's own domains, the Gemini key and the install policy.

---

## Engineering Highlights

- **Navigation rules** (`extension/background.js`): declarativeNetRequest rules redirect every top-level navigation to the check page before any request leaves the browser. Higher-priority allow rules let through the most visited sites (`extension/rules/top_sites.json`), the company's allowlist and domains, and sites trusted in the last 7 days, and a rule above those sends pages on sites where anyone can publish (`config/user_content_hosts.yml`) back to the check, so they are trusted one page at a time.
- **Sandbox** (`sandbox/`): its own container, where Chromium's only way out is Stripe's smokescreen proxy, which refuses private, loopback and link-local addresses. Every visit gets a fresh browser context and downloads are denied, so only the facts and a screenshot go back to Rails, over an endpoint that needs a token.
- **Check pipeline** (`app/services/link_check.rb`): instant checks first (phishing feed, lookalikes of brands and of the company's own domains, domain age over RDAP), skipping the visit when they already decide. After a redirect, the original link's own warning signs still count, because phishing links often send scanners somewhere harmless.
- **Gemini Decisions client** (`app/services/decisions_client.rb`, `app/services/page_questions.rb`): one call per page with a low-resolution screenshot, the page text and the address without its query string. It asks a brand choice, six yes/no questions and a 0–3 phishing score, and every answer comes back as a probability.
- **Verdict** (`app/services/verdict.rb`): turns answers and facts into safe, suspicious or dangerous with plain-language reasons. A page that looks like a brand on a domain the brand doesn't own and asks for a login or payment is blocked, the thresholds come from the evaluation run, and when Gemini is unavailable the facts decide on their own.
- **Access rules** (`db/migrate/20261201100002_lock_down_for_supabase.rb`): the dashboard reads Supabase straight from the browser, so row-level security limits each admin to their own company's checks, devices and screenshots, and the Gemini key column can't be read at all.
- **End-to-end tests** (`e2e/`): Playwright drives Chromium with the extension against fake phishing sites under `.test` domains, and the sites' request logs show the employee's browser never contacted a site before its verdict.

---

## Detection Accuracy

`lib/tasks/eval.rake` runs the full pipeline, with the phishing feed switched off, on live phishing links from phishunt.io and real sites ranked 10k–60k on Tranco (just below the trusted top sites), then searches the thresholds. On the pages that loaded in the sandbox, Link Check caught 98.2% of phishing (76.8% blocked outright), warned on 6.1% of real sites and blocked none.

---

## Dashboard

Plain HTML and JavaScript in `docs/`, served by GitHub Pages. Admins sign in with Supabase Auth, the latest checks load straight from Postgres and update live over Supabase Realtime, and screenshots open through signed links to a private bucket. Settings are saved through the API, so a company's Gemini key is never sent back to the browser.

---

## Company Install

Companies force-install the extension through Chrome or Edge policy, with no Web Store. The policy JSON on the Settings page installs the signed extension from GitHub Pages, gives it the company's organization key and turns off the browser's page preloading. `bin/pack-extension` signs it with `config/extension_key.pem`, which fixes the extension's ID.

**Setup:** keep a backup of `config/extension_key.pem`; a new key means a new extension ID.

---

## Hosting

Vercel runs the API (`Dockerfile.vercel`) and the sandbox (`sandbox/Dockerfile.vercel`) as containers, plus a daily cron (`vercel.json`) that deletes screenshots and page text after 30 days and refreshes the phishing feed. Supabase holds the database, sign-in, screenshots and live updates, and GitHub Pages serves the dashboard and the signed extension.

**Setup:** run the migrations against Supabase with `RAILS_ENV=production` so the access rules are created (the command is at the top of `compose.dev.yml`).

---

## Configuration

The API's environment on Vercel:

| Variable | What it is |
|---|---|
| `DATABASE_URL` | Supabase Postgres through the transaction pooler |
| `SUPABASE_URL`, `SUPABASE_PUBLISHABLE_KEY` | the Supabase project and its publishable key, for checking dashboard sessions |
| `SUPABASE_SECRET_KEY` | the project's `service_role` key, for storing and deleting screenshots |
| `SANDBOX_URL`, `SANDBOX_TOKEN` | the sandbox and the token it requires (32 characters or more; the sandbox gets the same one) |
| `CRON_SECRET` | the token Vercel Cron sends to `/cron/daily` |
| `DASHBOARD_ORIGINS` | the dashboard's origin, allowed to call the admin API |
| `SECRET_KEY_BASE`, `AR_ENCRYPTION_PRIMARY_KEY`, `AR_ENCRYPTION_DETERMINISTIC_KEY`, `AR_ENCRYPTION_KEY_DERIVATION_SALT` | Rails' keys; the last three protect each company's stored Gemini key |
| `PORT` | the port Puma listens on (8080) |

Each company adds its own free Gemini key in Settings. `GEMINI_API_KEY` in `.env` is only for the end-to-end tests and the evaluation run.

---

## Tech Stack

- **Extension:** Chrome and Edge Manifest V3, declarativeNetRequest
- **API:** Ruby on Rails 8.1 (API only), Postgres
- **Dashboard:** HTML, JavaScript, supabase-js
- **Data and sign-in:** Supabase (Postgres, Auth, Storage, Realtime)
- **Sandbox:** headless Chromium, Ferrum, Stripe smokescreen, Puma
- **AI:** Gemini Decisions API (`gemini-decision-1`)
- **Tests:** Minitest, WebMock, Playwright
- **Hosting:** Vercel (containers and cron), Supabase, GitHub Pages

---

## Credit

Phishing domains from [Phishing.Database](https://github.com/Phishing-Database/Phishing.Database) (MIT). Most visited sites from [Tranco](https://tranco-list.eu). Evaluation phishing links from [phishunt.io](https://phishunt.io) (CC0). Domain ages from RDAP through [rdap.org](https://rdap.org). Egress proxy: Stripe's [smokescreen](https://github.com/stripe/smokescreen).
