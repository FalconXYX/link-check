# Domain registration age from RDAP (free, no key), cached for a week. A lookup that found no
# date (not registered yet, rate limited, timed out) is retried after an hour.
module DomainAge
  RDAP = "https://rdap.org/domain/"
  KEEP = 7.days
  RETRY = 1.hour

  module_function

  # Days since registration, or nil when unknown.
  def days(domain)
    return nil if domain.blank? || domain.match?(UrlSignals::IPV4) || domain.include?(":")

    record = DomainRecord.find_by(domain:)
    if record.nil? || record.checked_at < (record.registered_on ? KEEP : RETRY).ago
      registered_on = fetch(domain) || record&.registered_on # a failed refresh keeps the known date
      record = DomainRecord.upsert({ domain:, registered_on:, checked_at: Time.current }, unique_by: :domain) && DomainRecord.find_by(domain:)
    end
    record&.registered_on && (Date.current - record.registered_on).to_i
  end

  def fetch(domain, url: "#{RDAP}#{domain}", hops: 3)
    uri = URI(url)
    response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: 2, read_timeout: 3) do |http|
      http.get(uri.request_uri, "Accept" => "application/rdap+json, application/json")
    end
    return fetch(domain, url: URI.join(url, response["location"]).to_s, hops: hops - 1) if response.is_a?(Net::HTTPRedirection) && hops.positive?
    return nil unless response.is_a?(Net::HTTPSuccess)

    event = Array(JSON.parse(response.body)["events"]).find { |item| item["eventAction"] == "registration" }
    event && Date.parse(event["eventDate"])
  rescue StandardError
    nil
  end
end
