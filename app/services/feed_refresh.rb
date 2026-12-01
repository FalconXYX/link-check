# Downloads the free Phishing.Database list of active phishing domains (MIT license) into
# FeedEntry. The daily job (CronController) runs it.
module FeedRefresh
  BATCH = 10_000
  ATTEMPTS = 3
  RETRY_WAIT = 5 # seconds, more after each failure

  module_function

  # The number of hosts loaded. A failed download, or a list that looks empty, is tried again.
  def run
    attempt = 1
    begin
      hosts = download
      replace(hosts)
      hosts.size
    rescue StandardError => e
      raise if attempt >= ATTEMPTS

      Rails.logger.warn("[FeedRefresh] attempt #{attempt} failed: #{e.message}")
      sleep(RETRY_WAIT * attempt)
      attempt += 1
      retry
    end
  end

  # Tenant hosts on user-content platforms (evil.web.app) stay. The platforms, their shared
  # endpoints (s3.us-east-1.amazonaws.com) and other public suffixes are never blocked as a whole.
  def download
    uri = URI(FeedEntry::SOURCE_URL)
    body = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 10, read_timeout: 60) do |http|
      response = http.get(uri.request_uri)
      raise "feed download failed: HTTP #{response.code}" unless response.is_a?(Net::HTTPSuccess)

      response.body
    end

    hosts = body.each_line.filter_map do |line|
      host = line.strip.downcase
      next if host.empty? || host.start_with?("#") || !host.include?(".") || host.length > UrlSignals::MAX_HOST

      host unless Brands.platform_host?(host)
    end.uniq
    raise "feed looked empty (#{hosts.size} hosts)" if hosts.size < 1_000

    hosts
  end

  # One transaction, so checks running meanwhile see the old full list until the new one is in.
  def replace(hosts)
    now = Time.current
    FeedEntry.transaction do
      FeedEntry.delete_all
      hosts.each_slice(BATCH) do |slice|
        FeedEntry.insert_all(slice.map { |host| { host:, source: "phishing.database", created_at: now, updated_at: now } })
      end
    end
  end
end
