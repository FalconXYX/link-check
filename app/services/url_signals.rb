# Facts about a URL that don't require visiting it.
class UrlSignals
  IPV4 = /\A\d{1,3}(\.\d{1,3}){3}\z/
  MAX_HOST = 253
  # RFC 3986 rejects characters browsers send as they are (| [ ] { } ^ ` \, a stray %, non-ASCII),
  # so anything outside this set is percent-encoded in the path, query and fragment before parsing.
  UNSAFE = %r{[^A-Za-z0-9\-._~!$&'()*+,;=:@/?%]|%(?![0-9A-Fa-f]{2})}n

  attr_reader :url, :uri, :host, :domain

  def self.normalize(raw)
    uri = parse(raw.to_s.strip)
    raise URI::InvalidURIError, "not a web link" unless %w[http https].include?(uri.scheme&.downcase)

    uri.scheme = uri.scheme.downcase
    uri.host = uri.host.downcase
    uri.to_s
  end

  # Raises URI::InvalidURIError for addresses without a host (about:blank, blob:, data:) and for
  # hosts too long to be real. The whole address has no length limit, so padding a link can't
  # stop it from getting a verdict.
  def self.parse(text)
    text = text.to_s
    authority = text[%r{\A[a-z][a-z0-9+.\-]*://[^/?#]*}i].to_s
    rest, hash, fragment = text.delete_prefix(authority).partition("#")
    uri = URI.parse(authority + escape(rest) + hash + escape(fragment))
    raise URI::InvalidURIError, "no host" if uri.host.blank?
    raise URI::InvalidURIError, "host too long" if uri.host.length > MAX_HOST

    uri
  end

  def self.escape(part) = part.b.gsub(UNSAFE) { |char| format("%%%02X", char.ord) }.force_encoding(Encoding::UTF_8)

  # ignore_private: true skips the platform suffixes in the public suffix list: gitlab.io, not
  # acme.gitlab.io, for acme.gitlab.io.
  def self.registrable_domain(host, ignore_private: false)
    return host if host.match?(IPV4) || host.include?(":")

    PublicSuffix.domain(host, ignore_private:) || host
  rescue PublicSuffix::Error
    host
  end

  def initialize(url)
    @url = url
    @uri = self.class.parse(url)
    @host = uri.host.downcase.delete_prefix("[").delete_suffix("]")
    @domain = self.class.registrable_domain(host)
  end

  def ip_host? = host.match?(IPV4) || host.include?(":")

  def punycode? = host.split(".").any? { |part| part.start_with?("xn--") }

  def unicode_host = Lookalike.unicode(host)

  def user_content? = platform.present?

  # The user-content host this host is on ("sharepoint.com" for contoso.sharepoint.com), or nil.
  def platform
    @platform = Brands.user_content_platform(host) unless defined?(@platform)
    @platform
  end

  # Address without query string or fragment, which can carry personal data.
  def shareable_url
    "#{uri.scheme}://#{uri.host}#{":#{uri.port}" unless uri.port == uri.default_port}#{uri.path.presence || "/"}"
  end

  def official_for?(brand)
    return false if user_content?

    domains = brand.official_domains
    domains.include?(domain) || Brands.host_matches?(host, domains)
  end

  def protected_for?(organization)
    Brands.host_matches?(host, organization.protected_domain_list)
  end

  # Another site posing as one of the company's domains: a look-alike name (acme-c0rp.com), the
  # domain itself in front of another one (acme-corp.com.sso-verify.example), or a look-alike
  # tenant next to a tenant entry (acrne.sharepoint.com, acrne.my.salesforce.com). The platform's
  # or vendor's own sites never count.
  def company_lookalike(organization)
    return nil if protected_for?(organization)

    entries = organization.protected_domain_list
    entries.find { |entry| imitates_entry?(entry, entries) }
  end

  # A brand's name, keyword or whole domain in someone else's host. On a user-content host only
  # the publisher's part counts ("paypal-login" in paypal-login.sharepoint.com), never the
  # platform's own name.
  def brand_lookalike
    return nil if ip_host?

    label = user_content? ? tenant.split(".").last.to_s : Lookalike.label(domain)
    name = Lookalike.skeleton(label)
    # The whole host, so a brand in a subdomain counts too: "whatsapp.checkleaked.cc".
    parts = Lookalike.keyword_index(user_content? ? tenant : host)
    Brands.lookalike_index.each do |brand, names, keywords|
      next if official_for?(brand)
      return brand if name.present? && names.any? { |target| Lookalike.similar_skeletons?(name, target) }
      return brand if keywords.any? { |keyword, target| Lookalike.keyword_match?(parts, keyword, target) }
      return brand if brand.official_domains.any? { |official| in_subdomain?(official) }
    end
    nil
  end

  private

  # The labels in front of the user-content platform: "contoso" for contoso.sharepoint.com.
  def tenant = host.delete_suffix(platform).delete_suffix(".")

  # The labels in front of the registrable domain: "login" for login.acme.com, "" for acme.com.
  def subdomain = labels_before(host, domain)

  # "acrne.my" for acrne.my.salesforce.com in front of salesforce.com, "" for the domain itself.
  def labels_before(name, base) = name == base ? "" : name.delete_suffix(".#{base}")

  # A whole domain in front of this host's own: acme-corp.com in acme-corp.com.sso-verify.example.
  def in_subdomain?(name) = ".#{subdomain}.".include?(".#{name}.")

  def imitates_entry?(entry, entries)
    return true if in_subdomain?(entry)

    # acme.sharepoint.com: other tenants of the same platform, never the platform itself.
    if (base = Brands.user_content_platform(entry))
      return platform == base && similar_tenant?(tenant, entry.delete_suffix(base).delete_suffix("."))
    end

    target = self.class.registrable_domain(entry, ignore_private: true)
    if target != entry && vendor?(target, entries)
      # acme.my.salesforce.com, acme.gitlab.io: other tenants of that vendor, never its other sites.
      # A domain that isn't a brand's may be the company's own (portal.acme.com without acme.com),
      # so there only a tenant that reads exactly like the entry's counts: p0rtal, not portal2.
      self.class.registrable_domain(host, ignore_private: true) == target &&
        similar_tenant?(labels_before(host, target), labels_before(entry, target), exact: !Brands.official_host?(target))
    else
      !user_content? && target != domain && Lookalike.imitates?(domain, target)
    end
  end

  # The registrable domain of a subdomain entry is a vendor's (salesforce.com for
  # acme.my.salesforce.com, gitlab.io for acme.gitlab.io) unless the company lists it too
  # (acme.com next to hr.acme.com).
  def vendor?(target, entries)
    Brands.official_host?(target) || entries.none? { |entry| entry.delete_prefix("www.") == target }
  end

  # A tenant that reads like the entry's once look-alike letters are folded (acrne for acme) or,
  # unless exact, is a typo or two away from it.
  def similar_tenant?(name, target, exact: false)
    return false if name.blank? || name == target

    folded, folded_target = Lookalike.skeleton(name), Lookalike.skeleton(target)
    Lookalike.similar_skeletons?(folded, folded_target) && (!exact || folded == folded_target)
  end
end
