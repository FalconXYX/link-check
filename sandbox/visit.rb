# frozen_string_literal: true

require "ferrum"
require "net/http"
require "uri"

# Opens one untrusted link in the container's Chromium and reports what the page showed.
# Each visit gets a fresh browser context: no cookies, no history, no logins.
module Visit
  # The page couldn't be opened or judged. The message says why in plain words.
  class Failed < StandardError; end
  # The sandbox's own browser isn't working.
  class Down < StandardError; end

  DEVTOOLS = "http://127.0.0.1:9222" # Chrome only answers DevTools requests addressed to an IP or localhost
  NAVIGATION_TIMEOUT = 8
  SETTLE_TIMEOUT = 2
  MIN_SETTLE = 1.5
  CHROME_START_TIMEOUT = 20
  # The start of smokescreen's own error pages: refused, timed out, unreachable, no such host.
  PROXY_PAGE = /\A(Egress proxying is denied|Timed out connecting to remote host|Failed to connect to remote host|
                   Failed to resolve remote hostname|Request rejected by proxy)/x
  PRIVATE_ADDRESS = "points to a private or blocked network address"
  DOWN = "the sandbox isn't responding"
  WINDOWS = "Windows NT 10.0; Win64; x64"
  # Content types Chrome shows in the tab. A page or frame of any other type is saved as a file.
  SHOWN_TYPES = %r{\A(text/(?!(x-)?(csv|comma-separated-values|tab-separated-values|calendar|vcard|rtf)\z)|image/|audio/|video/|
                    multipart/|message/rfc822\z|application/(xhtml\+xml|xml|json|pdf|javascript|ecmascript|x-javascript|[\w.+-]+\+(xml|json))\z)}x

  # Chrome's network errors in plain words. Smokescreen refuses private addresses with a 407,
  # which Chrome reports as ERR_PROXY_AUTH_UNSUPPORTED.
  NET_ERRORS = {
    "ERR_PROXY_AUTH_UNSUPPORTED" => PRIVATE_ADDRESS,
    "ERR_TUNNEL_CONNECTION_FAILED" => "the site couldn't be reached",
    "ERR_NAME_NOT_RESOLVED" => "the site couldn't be reached",
    "ERR_ADDRESS_UNREACHABLE" => "the site couldn't be reached",
    "ERR_CONNECTION_" => "the site couldn't be reached",
    "ERR_EMPTY_RESPONSE" => "the site sent an empty response",
    "ERR_TIMED_OUT" => "the site didn't respond",
    "ERR_CERT_" => "the site's security certificate isn't valid",
    "ERR_SSL_" => "the site's secure connection failed",
    "ERR_HTTP2_" => "the site's connection failed",
    "ERR_HTTP_RESPONSE_CODE_FAILURE" => "the site returned an error page",
    "Timed out waiting for evaluated script" => "the page stopped responding",
    "Cannot find context with specified id" => "the page kept changing while it loaded",
    "NoSuchTargetError" => "the page crashed while loading",
  }.freeze
  DOWN_ERRORS = [SystemCallError, SocketError, Ferrum::ConnectTimeoutError, Ferrum::ProcessTimeoutError,
                 Ferrum::DeadBrowserError, Ferrum::NoWebSocketUrlError].freeze

  FORMS_JS = <<~JS
    (() => {
      const inputs = [...document.querySelectorAll("input")];
      const text = (i) => `${i.name || ""} ${i.id || ""} ${i.placeholder || ""} ${i.getAttribute("aria-label") || ""}`;
      const password = inputs.some((i) => i.type === "password");
      const card = inputs.some((i) => /cc-(number|csc|exp)/.test(i.autocomplete || "") ||
        /card.?num|cardnumber|cvv|cvc|security.?code|iban|routing/i.test(text(i)));
      const actions = [...document.forms]
        .filter((f) => f.querySelector("input[type=password]") || /card|cvv|cvc/i.test(f.innerHTML))
        .map((f) => f.action).filter(Boolean);
      return { password, card, actions };
    })()
  JS

  TEXT_JS = "document.body ? document.body.innerText.slice(0, 6000) : ''"

  module_function

  # What the page showed: final address, redirects, title, text, forms, the names of files it tried
  # to save (Chrome's names, then pages or frames that were files as [name, type]) and a JPEG screenshot.
  def run(url)
    wait_for_chrome
    browser = Ferrum::Browser.new(url: DEVTOOLS, timeout: NAVIGATION_TIMEOUT, process_timeout: 5)
    context = browser.contexts.create
    page = context.create_page
    disguise(browser, page)
    # Sent on the page's own session, so this visit only hears about its own downloads.
    page.command("Browser.setDownloadBehavior", behavior: "deny", browserContextId: context.id, eventsEnabled: true)

    redirects = []
    saved = [] # Chrome's name for each file the page tried to save, including blob: and <a download> files
    file_responses = [] # pages or frames that were files rather than something to show
    page.on("Browser.downloadWillBegin") { |params| saved << params["suggestedFilename"].to_s }
    page.on("Network.requestWillBeSent") do |params|
      # The top-level frame's id equals the page's target id.
      redirects << params.dig("request", "url") if params["type"] == "Document" && params["frameId"] == page.target_id
    end
    proxy_error = nil # set when the page in the tab is the proxy's own error page
    page.on("Network.responseReceived") do |params|
      next unless params["type"] == "Document"

      response = params["response"].to_h
      proxy_error = proxy_error_in(response) if params["frameId"] == page.target_id
      file = download_response(response)
      file_responses << file if file
    end

    started = now
    begin
      page.go_to(url)
    rescue Ferrum::PendingConnectionsError, Ferrum::TimeoutError
      # Slow pages still get judged on whatever rendered.
    end
    # Give delayed scripts (timed redirects, auto-downloads) a moment, then wait for quiet.
    remaining = MIN_SETTLE - (now - started)
    sleep(remaining) if remaining.positive?
    page.network.wait_idle(timeout: SETTLE_TIMEOUT)

    text = read(page, TEXT_JS, "").to_s
    seen = {
      final_url: page.url,
      redirects: redirects.uniq,
      title: read(page, "document.title", "").to_s,
      text:,
      forms: read(page, FORMS_JS, {}).to_h,
      saved_downloads: saved,
      file_responses:,
      screenshot: page.screenshot(format: "jpeg", quality: 60, encoding: :base64),
    }
    # The proxy's own error page is never judged as the site. Checked last, by its header or its
    # text, since the header's event can arrive just after the page is read.
    proxy_error ||= text[PROXY_PAGE]
    raise Failed, proxy_error.match?(/denied/i) ? PRIVATE_ADDRESS : "the site couldn't be reached" if proxy_error

    seen
  rescue Ferrum::Error, SystemCallError, SocketError => e
    raise(DOWN_ERRORS.any? { |klass| e.is_a?(klass) } ? Down : Failed, describe(e))
  ensure
    begin
      context&.dispose
    rescue StandardError
      nil
    end
    begin
      browser&.quit # a browser we connected to: closes our connection only, never Chromium itself
    rescue StandardError
      nil
    end
  end

  # A page can redefine what these scripts use (document.title, innerText, String.prototype.slice)
  # so they throw. The visit then goes on without that value: the screenshot still reaches Gemini,
  # and the page's own error text never becomes the reason shown to the employee.
  def read(page, script, fallback)
    page.evaluate(script) || fallback
  rescue Ferrum::JavaScriptError
    fallback
  end

  def describe(error)
    return DOWN if DOWN_ERRORS.any? { |klass| error.is_a?(klass) }
    return "the page stopped responding" if error.is_a?(Ferrum::ScriptTimeoutError)
    return "the page's scripts failed" if error.is_a?(Ferrum::JavaScriptError)

    message = error.message.to_s
    NET_ERRORS.find { |code, _| message.include?(code) }&.last || message.lines.first.to_s.strip[0, 120]
  end

  # Smokescreen answers a plain-http request it couldn't complete (timed out, refused, no such host)
  # with its own error page, marked by this header, which must never be judged as the site. Over
  # https it can only fail the tunnel, a network error, so a site's own copy of the header counts there for nothing.
  def proxy_error_in(response)
    return unless response["url"].to_s.start_with?("http://")

    value = response["headers"].to_h.find { |name, _| name.casecmp?("x-smokescreen-error") }&.last.to_s
    value unless value.empty?
  end

  # [file name, type] when a page or frame response is a file Chrome saves instead of showing.
  def download_response(response)
    return unless response["status"].to_i.between?(200, 299)

    disposition = response["headers"].to_h.find { |name, _| name.casecmp?("content-disposition") }&.last.to_s
    type = response["mimeType"].to_s.downcase
    return unless disposition.match?(/\A\s*attachment\b/i) || (!type.empty? && !type.match?(SHOWN_TYPES))

    [disposition[/filename\*?=(?:UTF-8'')?"?([^";]+)/i, 1] || url_file_name(response["url"]) || "file", type]
  end

  def url_file_name(url)
    name = URI.parse(url.to_s).path.to_s.split("/").last
    name = URI.decode_uri_component(name).scrub if name
    name unless name.nil? || name.empty?
  rescue URI::Error, ArgumentError
    nil
  end

  # Chromium starts with the container; the first visit after a cold start waits for it.
  def wait_for_chrome
    deadline = now + CHROME_START_TIMEOUT
    loop do
      begin
        return if Net::HTTP.get_response(URI("#{DEVTOOLS}/json/version")).is_a?(Net::HTTPSuccess)
      rescue SystemCallError, IOError, Net::OpenTimeout, Net::ReadTimeout
        nil
      end
      raise Down, DOWN if now > deadline

      sleep 0.2
    end
  end

  # navigator.platform and the client hints match the Windows user agent, as on an employee's PC.
  def disguise(browser, page)
    version = browser.version
    agent = version.user_agent.to_s.sub(/\([^)]*\)/, "(#{WINDOWS})").sub("HeadlessChrome/", "Chrome/")
    major = agent[%r{Chrome/(\d+)}, 1] || "131"
    full = version.product.to_s[%r{/(#{major}\.[\d.]+)}, 1] || "#{major}.0.0.0"
    brands = [["Google Chrome", major, full], ["Chromium", major, full], ["Not_A Brand", "24", "24.0.0.0"]]
    page.command(
      "Emulation.setUserAgentOverride",
      userAgent: agent, acceptLanguage: "en-US,en", platform: "Win32",
      userAgentMetadata: {
        brands: brands.map { |name, short, _| { brand: name, version: short } },
        fullVersionList: brands.map { |name, _, long| { brand: name, version: long } },
        platform: "Windows", platformVersion: "15.0.0", architecture: "x86", model: "", mobile: false, bitness: "64", wow64: false,
      },
    )
  rescue Ferrum::BrowserError => e
    warn("[sandbox] user agent override failed: #{e.message}") # the visit still goes ahead
  end

  def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
end
