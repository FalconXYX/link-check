namespace :extension do
  desc "Write extension/rules/top_sites.json from the free Tranco top-sites list (top 10,000, minus hosts where anyone can publish)"
  task top_sites: [:environment, :user_content_hosts] do
    require "zip"
    size = Integer(ENV.fetch("TOP_SITES", 10_000))
    uri = URI("https://tranco-list.eu/top-1m.csv.zip")
    zip = Net::HTTP.get_response(uri)
    zip = Net::HTTP.get_response(uri = URI.join(uri, zip["location"])) while zip.is_a?(Net::HTTPRedirection)
    raise "Tranco download failed: HTTP #{zip.code}" unless zip.is_a?(Net::HTTPSuccess)

    csv = Zip::InputStream.open(StringIO.new(zip.body)) { |io| io.get_next_entry && io.read }
    domains = csv.each_line.first(size * 2).filter_map { |line| line.split(",", 2).last.to_s.strip.downcase.presence }
    # The allow rule covers every subdomain, so shared suffixes where anyone can get one (gitlab.io,
    # pp.ua, translate.goog: public suffixes, ICANN or private) and user-content hosts are left out.
    # Parents like google.com stay trusted: the extension's higher-priority rule still checks
    # user-content hosts under them (sites.google.com, docs.google.com).
    domains = domains.reject { |domain| PublicSuffix.domain(domain).nil? || Brands.user_content_host?(domain) }
    domains = domains.first(size)

    rules = [{ id: 1, priority: 2, action: { type: "allow" }, condition: { requestDomains: domains, resourceTypes: ["main_frame"] } }]
    Rails.root.join("extension/rules/top_sites.json").write(JSON.generate(rules))
    puts "Wrote #{domains.size} trusted top sites"
  end

  # The extension checks these hosts page by page with this copy until its first config arrives
  # from the server, so the top-sites rule never lets them through. Run after editing the YAML.
  desc "Write extension/rules/user_content_hosts.json from config/user_content_hosts.yml"
  task user_content_hosts: :environment do
    hosts = Brands.user_content_hosts.uniq.sort
    Rails.root.join("extension/rules/user_content_hosts.json").write("#{JSON.pretty_generate(hosts)}\n")
    puts "Wrote #{hosts.size} user-content hosts"
  end
end
