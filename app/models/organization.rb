class Organization < ApplicationRecord
  # Days the browser skips checks on a site that passed a full check.
  TRUST_DAYS = 7
  # Pasted lists use any whitespace (non-breaking spaces too), commas, semicolons and zero-width characters.
  DOMAIN_SEPARATORS = /[[:space:],;\u200B-\u200D\u2060\uFEFF]+/
  LABEL = /[a-z0-9_](?:[a-z0-9_-]{0,61}[a-z0-9_])?/
  HOSTNAME = /\A(?=.{1,253}\z)(?:#{LABEL}\.)*#{LABEL}\z/

  has_secure_token :api_key, length: 36
  encrypts :gemini_api_key

  has_many :devices, dependent: :destroy
  has_many :checks, dependent: :destroy

  normalizes :name, with: ->(name) { name.to_s.squish }
  # One lowercase ASCII hostname per line: Chrome's rules reject anything else.
  normalizes :allowlist, :protected_domains, with: ->(text) { parse_domains(text).join("\n") }

  # owner_id is the Supabase Auth user who created the company: its one admin.
  validates :owner_id, presence: true
  validates :name, presence: true, length: { maximum: 80 }

  def self.for_api_key(token)
    return if token.blank? || token.length > 100

    find_by(api_key: token)
  end

  def self.parse_domains(text)
    domain_entries(text).filter_map { |_entry, host| host }.uniq
  end

  # Entries that aren't site addresses, so parse_domains leaves them out.
  def self.invalid_domains(text)
    domain_entries(text).filter_map { |entry, host| entry unless host }.uniq
  end

  # "Left out “acme”: not a site address." for the notice after saving, or nil.
  def self.invalid_domains_note(text)
    skipped = invalid_domains(text)
    return if skipped.empty?

    list = skipped.first(5).map { |entry| "“#{entry.truncate(60)}”" }.to_sentence
    "Left out #{list}: not #{skipped.one? ? "a site address" : "site addresses"}."
  end

  def self.domain_entries(text)
    text.to_s.dup.force_encoding(Encoding::UTF_8).scrub("").split(DOMAIN_SEPARATORS).reject(&:empty?).map { |entry| [entry, hostname(entry)] }
  end

  # "Müller.de", "https://www.acme.com/login" or "*.acme.com:8443" -> "xn--mller-kva.de", "acme.com", "acme.com".
  # "www." is dropped when what's left is a site too: "www.github.io" stays, since github.io isn't one.
  # It also stays on platforms where anyone can publish: "jotform.com" would cover every form made there.
  # Nil for anything that isn't a hostname under a public suffix ("com", "github.io" and "intranet" included).
  def self.hostname(entry)
    host = entry.downcase.sub(%r{\A[a-z][a-z0-9+.-]*://}, "").sub(%r{[/?#\\].*\z}m, "").sub(/\A.*@/, "").sub(/:\d*\z/, "")
    host = SimpleIDN.to_ascii(host.delete_prefix("*.").delete_prefix(".").chomp(".")).downcase
    SimpleIDN.to_unicode(host) # rejects broken punycode
    return unless site?(host)

    bare = host.delete_prefix("www.")
    bare != host && site?(bare) && !Brands.platform_host?(bare) ? bare : host
  rescue SimpleIDN::ConversionError, ArgumentError, EncodingError
    nil
  end

  def self.site?(host) = host.match?(HOSTNAME) && PublicSuffix.valid?(host)

  # The company's own Gemini key (free tier). Falls back to the server's key, if one is set.
  def gemini_key
    gemini_api_key.presence || ENV["GEMINI_API_KEY"].presence
  end

  def allowlist_entries = self.class.parse_domains(allowlist)

  def protected_domain_list = self.class.parse_domains(protected_domains)

  # What the extension needs. It fetches this at startup, when its options change, and hourly.
  def config_payload
    {
      organization: name,
      allowlist: allowlist_entries,
      protected_domains: protected_domain_list,
      user_content_hosts: Brands.user_content_hosts,
      trust_days: TRUST_DAYS,
    }
  end
end
