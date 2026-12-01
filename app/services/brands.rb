# Brand catalogue from config/brands.yml plus the user-content host list.
module Brands
  # domains lend their names to the lookalike rules; other_domains are just as official but are
  # ordinary words (outlook.com).
  Brand = Data.define(:key, :name, :domains, :other_domains, :keywords) do
    def official_domains = domains + other_domains
  end

  module_function

  def all
    @all ||= YAML.load_file(Rails.root.join("config/brands.yml")).map do |key, attrs|
      Brand.new(key:, name: attrs.fetch("name"), domains: attrs.fetch("domains"), other_domains: attrs.fetch("other_domains", []),
                keywords: attrs.fetch("keywords", []))
    end.freeze
  end

  def find(key)
    index[key]
  end

  def index
    @index ||= all.index_by(&:key)
  end

  # Each brand with the folded forms of its domain names and keywords, worked out once.
  def lookalike_index
    @lookalike_index ||= all.map do |brand|
      names = brand.domains.map { |domain| Lookalike.skeleton(Lookalike.label(domain)) }.uniq
      [brand, names, brand.keywords.map { |keyword| [keyword, Lookalike.skeleton(keyword)] }]
    end.freeze
  end

  def user_content_hosts
    @user_content_hosts ||= YAML.load_file(Rails.root.join("config/user_content_hosts.yml")).freeze
  end

  def user_content_host?(host)
    host_matches?(host, user_content_hosts)
  end

  # The user-content host a host is on: "sharepoint.com" for "contoso.sharepoint.com", else nil.
  def user_content_platform(host)
    host = host.to_s.downcase
    user_content_hosts.select { |base| host == base || host.end_with?(".#{base}") }.max_by(&:length)
  end

  # Never blocked as a whole: a user-content host, a domain above one (googleapis.com), or a
  # public suffix that many people's sites sit under (s3.us-east-1.amazonaws.com, pp.ua).
  def platform_host?(host)
    host = host.to_s.downcase
    user_content_hosts.any? { |base| base == host || base.end_with?(".#{host}") } || PublicSuffix.domain(host).nil?
  end

  # A brand's own site. Pages on its user-content hosts (contoso.sharepoint.com) don't count.
  def official_host?(host)
    !user_content_host?(host) && all.any? { |brand| host_matches?(host, brand.official_domains) }
  end

  def host_matches?(host, domains)
    host = host.to_s.downcase
    domains.any? { |domain| host == domain || host.end_with?(".#{domain}") }
  end
end
