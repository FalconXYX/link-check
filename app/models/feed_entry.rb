# Known phishing hosts from the free Phishing.Database feed (MIT license), refreshed daily (FeedRefresh).
class FeedEntry < ApplicationRecord
  SOURCE_URL = "https://raw.githubusercontent.com/Phishing-Database/Phishing.Database/master/phishing-domains-ACTIVE.txt"

  # Tenants on user-content platforms (evil.web.app) can be listed. The platforms themselves
  # (web.app, sites.google.com), shared endpoints under them (s3.us-east-1.amazonaws.com) and
  # brands' own sites never match, even when the feed lists them.
  def self.listed?(_url, host)
    host = host.to_s.downcase
    return false if host.blank? || host.length > UrlSignals::MAX_HOST || Brands.official_host?(host)

    candidates = candidate_hosts(host).reject { |candidate| Brands.platform_host?(candidate) }
    candidates.any? && where(host: candidates).exists?
  end

  # "a.b.example.com" also matches entries for "b.example.com" and "example.com".
  def self.candidate_hosts(host)
    labels = host.downcase.split(".")
    (0..labels.length - 2).map { |i| labels[i..].join(".") }
  end
end
