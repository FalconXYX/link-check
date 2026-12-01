#!/bin/sh
# Starts the egress proxy, then Chromium (started again if it ever exits), then the web server.
set -eu
export HOME=/tmp XDG_CONFIG_HOME=/tmp/.config XDG_CACHE_HOME=/tmp/.cache

# Chromium's only way out. Smokescreen refuses private, loopback and link-local addresses. It gives
# up on a site within 8 seconds (DNS, then connecting), as the visit's navigation does, so
# its error page always arrives while the visit still waits and is never judged as the site.
# SMOKESCREEN_EXTRA_ARGS is for the end-to-end tests only (an --allow-range for the fake sites on the
# test machine); production never sets it.
# shellcheck disable=SC2086
smokescreen --listen-ip=127.0.0.1 --listen-port=4750 --dns-timeout=2s --timeout=6s ${SMOKESCREEN_EXTRA_ARGS:-} >/dev/null 2>&1 &

# Pages should see an ordinary Windows Chrome of the installed version, not automation:
# phishing kits show a harmless page to anything that looks like a bot.
USER_AGENT="Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/$(cat /etc/chromium-major).0.0.0 Safari/537.36"

# No --remote-allow-origins: DevTools then refuses WebSocket connections that carry an Origin
# header, which is every connection a web page could make. "<-loopback>" sends even localhost
# requests through the proxy, which denies them, so page scripts can't reach DevTools or the server.
(
  while true; do
    rm -rf /tmp/profile
    chromium \
      --headless=new \
      --no-sandbox \
      --disable-gpu \
      --disable-dev-shm-usage \
      --no-first-run \
      --no-default-browser-check \
      --disable-background-networking \
      --disable-component-update \
      --disable-default-apps \
      --disable-extensions \
      --disable-sync \
      --disable-breakpad \
      --disable-crash-reporter \
      --disable-features=Translate,OptimizationHints,MediaRouter,DialMediaRouteProvider \
      --disable-blink-features=AutomationControlled \
      --mute-audio \
      --lang=en-US \
      --window-size=1280,800 \
      --user-agent="$USER_AGENT" \
      --proxy-server="http://127.0.0.1:4750" \
      --proxy-bypass-list="<-loopback>" \
      --user-data-dir=/tmp/profile \
      --remote-debugging-address=127.0.0.1 \
      --remote-debugging-port=9222 \
      about:blank >/dev/null 2>&1 || true
    sleep 1
  done
) &

exec bundle exec puma --bind "tcp://0.0.0.0:${PORT:-80}" --threads 4:4 --environment production /app/config.ru
