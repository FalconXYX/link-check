# Asks the sandbox service (sandbox/, its own container) to open a link in a throwaway Chromium
# and report what the page showed. Each visit gets a fresh browser context: no cookies, no
# history, no logins.
class Sandbox
  Visit = Data.define(:final_url, :redirects, :title, :text, :forms, :download_filename, :screenshot) do
    # Only the host is read, so whatever the path or the user name holds can't make an action
    # unreadable and hide where the form sends what's typed.
    def form_action_domains
      Array(forms[:actions]).filter_map do |action|
        scheme, host = action.to_s.match(%r{\A([a-z][a-z0-9+.\-]*://)(?:[^/?#]*@)?([^/?#]*)}i)&.captures
        UrlSignals.new("#{scheme}#{host}").domain.presence if scheme
      rescue URI::InvalidURIError
        nil
      end.uniq
    end
  end

  # The message says why in plain words ("the site couldn't be reached").
  class Error < StandardError; end

  DOWN = "the sandbox isn't responding"
  # A cold start takes a few seconds, and the visit itself up to about ten.
  OPEN_TIMEOUT = 10
  READ_TIMEOUT = 45
  # Windows names a file of these types as a program even when the address has no extension.
  PROGRAM_TYPES = { "application/x-msdownload" => "exe", "application/x-msdos-program" => "exe", "application/x-dosexec" => "exe",
                    "application/vnd.microsoft.portable-executable" => "exe", "application/x-msi" => "msi" }.freeze

  def self.visit(url)
    uri = URI.join(ENV.fetch("SANDBOX_URL", "http://localhost:3900"), "/visit")
    response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: OPEN_TIMEOUT, read_timeout: READ_TIMEOUT) do |http|
      http.post(uri.path, JSON.generate(url:), "Content-Type" => "application/json", "Authorization" => "Bearer #{ENV["SANDBOX_TOKEN"]}")
    end
    body = parse(response.body)
    return build(body) if response.is_a?(Net::HTTPSuccess) && body

    # 422: the site couldn't be opened. Anything else means the sandbox itself isn't working.
    error = clean(body&.dig("error")).truncate(200)
    raise Error, error if response.is_a?(Net::HTTPUnprocessableEntity) && error.present?

    Rails.logger.error("[Sandbox] HTTP #{response.code} from the sandbox")
    raise Error, DOWN
  rescue Timeout::Error, SocketError, SystemCallError, IOError, OpenSSL::SSL::SSLError, Net::HTTPBadResponse, Net::ProtocolError => e
    Rails.logger.error("[Sandbox] #{e.class}: #{e.message}")
    raise Error, DOWN
  end

  def self.parse(text)
    body = JSON.parse(text.to_s)
    body if body.is_a?(Hash)
  rescue JSON::ParserError
    nil
  end

  # Postgres can't store NUL characters, and a page can put them in its text, its title, a file's
  # name or a script error the sandbox reports.
  def self.clean(value) = value.to_s.delete("\u0000")

  def self.build(body)
    Visit.new(
      final_url: clean(body["final_url"]),
      redirects: Array(body["redirects"]).map { |url| clean(url) },
      title: clean(body["title"]),
      text: clean(body["text"]),
      forms: body["forms"].to_h.symbolize_keys,
      download_filename: download_filename(Array(body["saved_downloads"]), Array(body["file_responses"])),
      screenshot: Base64.decode64(body["screenshot"].to_s),
    )
  end

  # The file to judge when a visit tried to save several: the first risky one, so a harmless decoy
  # saved first can't hide the payload, else the first one. Chrome's own names (saved) come before
  # pages or frames that were files ([name, type] responses).
  def self.download_filename(saved, responses)
    names = saved.map { |name| clean(name).presence || "file" } + responses.map { |name, type| windows_name(clean(name), type) }
    names.find { |name| Verdict.risky_file?(name) } || names.first
  end

  # A program served without an extension gets the one Windows would give it.
  def self.windows_name(name, type)
    extension = PROGRAM_TYPES[type]
    extension && File.extname(name).empty? ? "#{name}.#{extension}" : name
  end
end
