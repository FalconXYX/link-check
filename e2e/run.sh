#!/usr/bin/env bash
# Runs the end-to-end suite once against the real stack on this Mac: the local Supabase (start it first
# with `supabase start`), the api and sandbox containers (compose.e2e.yml), the fake sites and the
# dashboard, driven by Chromium with the unpacked extension. Groups A (tests 1-5) and B (6-7) run
# together, then C (8) alone. Stops what it started. Secrets go from .env to the containers through the
# environment only.
#   e2e/run.sh [--last-failed]
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
mkdir -p e2e/results
LOG="$PWD/e2e/results/stack.log" # setup output, shown when a step fails
: > "$LOG"

# Values may be quoted, with a trailing comment or spaces (.env has GEMINI_API_KEY="…" ).
for name in GEMINI_API_KEY SANDBOX_TOKEN SECRET_KEY_BASE AR_ENCRYPTION_PRIMARY_KEY AR_ENCRYPTION_DETERMINISTIC_KEY \
  AR_ENCRYPTION_KEY_DERIVATION_SALT CRON_SECRET; do
  value=$(sed -n "s/^$name=//p" .env | tail -1 | sed 's/[[:space:]]#.*$//; s/[[:space:]]*$//' | tr -d "\"'\r")
  [ -n "$value" ] || { echo "Add $name to .env" >&2; exit 1; }
  export "$name=$value"
done

# The local Supabase's address and keys. Its Storage and auth admin API take the secret key only as a
# Bearer token, which Rails sends for JWT keys, so the api gets the service-role JWT. Its Realtime
# refuses the publishable key on the websocket, so the dashboard gets the anon JWT (the same public role).
supabase=$(supabase status -o env 2>/dev/null) || { echo "Start the local Supabase first: supabase start" >&2; exit 1; }
local_value() { printf '%s\n' "$supabase" | sed -n "s/^$1=\"\{0,1\}\([^\"]*\)\"\{0,1\}$/\1/p"; }
E2E_SUPABASE_URL=$(local_value API_URL)
E2E_SUPABASE_PUBLISHABLE_KEY=$(local_value PUBLISHABLE_KEY)
E2E_SUPABASE_ANON_KEY=$(local_value ANON_KEY)
E2E_SUPABASE_SECRET_KEY=$(local_value SERVICE_ROLE_KEY)
export E2E_SUPABASE_URL E2E_SUPABASE_PUBLISHABLE_KEY E2E_SUPABASE_ANON_KEY E2E_SUPABASE_SECRET_KEY

compose() { docker compose -f "$ROOT/compose.e2e.yml" "$@"; } # an absolute path: the tests run from e2e/
quiet() { "$@" >> "$LOG" 2>&1 || { tail -n 40 "$LOG" >&2; echo "Failed: $* (full output in $LOG)" >&2; return 1; }; }

pids=()
cleanup() {
  [ ${#pids[@]} -eq 0 ] || kill "${pids[@]}" 2>/dev/null || true
  compose down >> "$LOG" 2>&1 || true
}
trap cleanup EXIT

# Fresh fake sites every run (an empty request log), and the dashboard.
pkill -f 'e2e/sites/(server|dashboard)\.mjs' 2>/dev/null || true
node e2e/sites/server.mjs >> "$LOG" 2>&1 &
pids+=($!)
node e2e/sites/dashboard.mjs >> "$LOG" 2>&1 &
pids+=($!)

quiet compose up -d --build --wait --wait-timeout 300 || { compose logs --tail 30 >&2; exit 1; }
quiet compose exec -T api bin/rails db:migrate
# The image leaves script/ out, so the seed goes in on stdin.
seed=$(compose exec -T -e GEMINI_API_KEY api bin/rails runner - < script/e2e_seed.rb 2>> "$LOG") ||
  { tail -n 20 "$LOG" >&2; echo "Seeding the test company failed" >&2; exit 1; }
seeded() { printf '%s\n' "$seed" | sed -n "s/^$1=//p"; }
ORG_KEY=$(seeded ORG_KEY)
ADMIN_EMAIL=$(seeded ADMIN_EMAIL)
ADMIN_PASSWORD=$(seeded ADMIN_PASSWORD)
export ORG_KEY ADMIN_EMAIL ADMIN_PASSWORD
for pid in "${pids[@]}"; do
  kill -0 "$pid" 2>/dev/null || { tail -n 20 "$LOG" >&2; echo "A test server stopped: is port 8080, 8081 or 8765 in use?" >&2; exit 1; }
done

cd e2e
[ -d node_modules ] || quiet npm ci --no-audit --no-fund
[ -n "${CHROMIUM_PATH:-}" ] || quiet npx playwright install chromium

status=0
E2E_GROUP=ab npx playwright test --project=A --project=B --pass-with-no-tests "$@" || status=$?
E2E_GROUP=c npx playwright test --project=C --pass-with-no-tests "$@" || status=$((status ? status : $?))
exit "$status"
