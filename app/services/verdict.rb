# Turns URL facts, sandbox facts and Decisions API answers into safe / suspicious / dangerous.
class Verdict
  Reason = Data.define(:key, :text, :probability, :level) do
    def to_h = { key:, text:, probability:, level: }
  end
  Result = Data.define(:verdict, :score, :reasons)

  # Set from the evaluation run (bin/rails eval:tune); see docs in lib/tasks/eval.rake.
  THRESHOLDS = {
    brand_confidence: 0.6,
    asks: 0.6,
    org_asks: 0.5,
    fake_verification: 0.7,
    download_lure: 0.7,
    download_lure_overall: 1.0, # a download push only warns when the page also rates at least this
    addresses_ai: 0.6,
    blank: 0.7,
    new_domain_days: 30,
    overall_dangerous: 2.3,
    overall_suspicious: 1.8,
  }.freeze

  # Files that can run code or hide it: programs, scripts, installers, archives, disk images,
  # shortcuts, macro-enabled Office files, and web pages or images that run scripts once saved.
  RISKY_FILE = /\.(exe|scr|com|pif|cpl|dll|msc|msi|msix|msixbundle|appx|appxbundle|appinstaller|application|
                   bat|cmd|ps1|psm1|vbs|vbe|js|jse|wsf|wsh|hta|jar|sh|reg|lnk|url|scf|inf|chm|library-ms|search-ms|
                   iso|img|vhdx?|dmg|pkg|mpkg|deb|rpm|apk|zip|rar|7z|tar|gz|tgz|bz2|xz|cab|ace|arj|lzh|z|
                   docm|dotm|xlsm|xltm|xlam|xlsb|xll|pptm|potm|ppam|ppsm|sldm|iqy|slk|one|onepkg|
                   html?|xhtml|shtml|mht|mhtml|svgz?)\z/x

  def self.decide(...) = new(...).result

  # Windows drops trailing dots and spaces, so "invoice.exe. " still runs as a program.
  def self.risky_file?(name) = name.to_s.downcase.sub(/[.\s]+\z/, "").match?(RISKY_FILE)

  # facts: feed_hit, company_lookalike, brand_lookalike, domain_age_days, visit_error,
  #        download_filename, redirected_to, form_posts_to, password_field, card_field, safety_blocked,
  #        analysis_missing (the Decisions API call failed for a reason other than its safety filters)
  def initialize(organization:, signals:, final_signals:, facts:, answers:, thresholds: {})
    @t = THRESHOLDS.merge(thresholds)
    @organization = organization
    @signals = signals
    @final = final_signals || signals
    @facts = facts
    @answers = answers
    @danger = []
    @warn = []
    @info = []
  end

  def result
    instant_rules
    visit_rules
    answer_rules if @answers.present?

    verdict = if @danger.any? then "dangerous" elsif @warn.any? then "suspicious" else "safe" end
    overall = @answers.present? ? score_of("overall").to_f / 3 : 0
    score = [overall, (@danger.any? ? 0.9 : 0), (@warn.any? ? 0.6 : 0)].max.round(3)
    Result.new(verdict:, score:, reasons: (@danger + @warn + @info).map(&:to_h))
  end

  private

  def instant_rules
    danger(:feed, "On a public list of active phishing sites") if @facts[:feed_hit]
    if (target = @facts[:company_lookalike])
      danger(:company_lookalike, "#{@facts[:company_lookalike_host] || @signals.unicode_host} imitates your company's domain #{target}")
    end
    if (brand = @facts[:brand_lookalike])
      warn(:brand_lookalike, "#{@facts[:brand_lookalike_host] || @signals.unicode_host} imitates #{brand.name}'s web address")
    end
    warn(:punycode, "Uses look-alike characters in its address (#{@signals.unicode_host})") if @signals.punycode?
    warn(:ip_host, "Uses a bare IP address instead of a domain name") if @signals.ip_host?
  end

  def visit_rules
    warn(:sandbox, "Couldn't be opened in the sandbox: #{@facts[:visit_error]}") if @facts[:visit_error]
    download_rule
    @info << reason(:redirect, "Redirected to #{@final.unicode_host}") if @facts[:redirected_to]
    if @facts[:form_posts_to] && (@facts[:password_field] || @facts[:card_field])
      warn(:form_elsewhere, "Sends what you type to another site (#{@facts[:form_posts_to]})")
    end
    warn(:safety, "Google's safety filters blocked this page's content") if @facts[:safety_blocked]
    if @facts[:analysis_missing] && (@facts[:password_field] || @facts[:card_field])
      warn(:analysis_missing, "Asks for a password or card details, and the page couldn't be fully analyzed")
    end

    age = @facts[:domain_age_days]
    return unless age && age < @t[:new_domain_days]

    registered = "#{@facts[:domain_age_host] || "Domain"} registered #{age} #{"day".pluralize(age)} ago"
    if @facts[:password_field] || @facts[:card_field] || asks_anything?
      warn(:new_domain, "#{registered} and asks for sign-in or payment details")
    else
      @info << reason(:new_domain, registered)
    end
  end

  def answer_rules
    brand_key, brand_p = choice_of("brand")
    login = noul_of("asks_credentials")
    pay = noul_of("asks_payment")
    asks = [login, pay].max >= @t[:asks] || @facts[:password_field] || @facts[:card_field]
    org = @organization.name

    if brand_key == "org_self" && brand_p >= @t[:brand_confidence] && !@final.protected_for?(@organization) &&
       ([login, pay].max >= @t[:org_asks] || @facts[:password_field])
      danger(:org_brand, "Looks like a #{org} page, but #{@final.unicode_host} isn't a #{org} site", brand_p)
    elsif (brand = Brands.find(brand_key)) && brand_p >= @t[:brand_confidence] && !@final.official_for?(brand) && asks
      if brand_name_domain?(brand)
        warn(:brand_mismatch, "Looks like #{brand.name}, but #{@final.unicode_host} isn't one of #{brand.name}'s known addresses", brand_p)
      else
        danger(:brand_mismatch, "Looks like a #{brand.name} page, but #{@final.unicode_host} doesn't belong to #{brand.name}", brand_p)
      end
    end

    fake = noul_of("fake_verification")
    danger(:fake_verification, "Tells you to press keys or paste a command to \"verify\" yourself, a known malware trick", fake) if fake >= @t[:fake_verification]

    # Software sites legitimately offer downloads, so a push alone needs a second sign: a new domain
    # or a page that rates as at least somewhat suspicious.
    lure = noul_of("download_lure")
    if lure >= @t[:download_lure] && (score_of("overall").to_f >= @t[:download_lure_overall] || new_domain?)
      warn(:download_lure, "Pushes you to download or install something", lure)
    end

    ai = noul_of("addresses_ai")
    warn(:addresses_ai, "Contains hidden instructions aimed at security scanners", ai) if ai >= @t[:addresses_ai]

    # Domain age says nothing on a host where anyone can publish, so a gate there always counts.
    blank = noul_of("blank_or_gate")
    if blank >= @t[:blank] && (new_domain? || @final.user_content? || @signals.user_content?)
      warn(:blank_or_gate, "Shows only a blank or bot-check page, a common way to hide from scanners", blank)
    end

    overall = score_of("overall").to_f
    if overall >= @t[:overall_dangerous]
      danger(:overall, "Rated almost certainly phishing or a scam", (overall / 3).round(2))
    elsif overall >= @t[:overall_suspicious]
      warn(:overall, "Rated suspicious overall", (overall / 3).round(2))
    end

    return if @danger.empty? && @warn.empty?

    @info << reason(:asks_credentials, "Asks for a password or sign-in", login) if login >= @t[:asks]
    @info << reason(:asks_payment, "Asks for card or bank details", pay) if pay >= @t[:asks]
  end

  def download_rule
    return unless (file = @facts[:download_filename])

    if self.class.risky_file?(file)
      danger(:download, "Downloads a risky file (#{file})")
    else
      warn(:download, "Downloads a file (#{file})")
    end
  end

  # The brand's own name on a country ending (amazon.com.br for Amazon) is probably one of its
  # country sites, so a mismatch there warns instead of blocking. Never on user-content hosts.
  def brand_name_domain?(brand)
    return false if @final.user_content? || !@final.domain.match?(/\.[a-z]{2}\z/)

    name = Lookalike.label(@final.domain)
    brand.domains.any? { |domain| Lookalike.label(domain) == name }
  end

  def new_domain?
    (age = @facts[:domain_age_days]) && age < @t[:new_domain_days]
  end

  def asks_anything?
    @answers.present? && [noul_of("asks_credentials"), noul_of("asks_payment")].max >= @t[:asks]
  end

  def noul_of(key) = @answers.dig(key, "noul").to_f

  def choice_of(key) = [@answers.dig(key, "choice").to_s, @answers.dig(key, "confidence").to_f]

  def score_of(key) = @answers.dig(key, "score")

  def reason(key, text, probability = nil, level = "info") = Reason.new(key: key.to_s, text:, probability: probability&.round(2), level:)

  def danger(key, text, probability = nil) = @danger << reason(key, text, probability, "danger")

  def warn(key, text, probability = nil) = @warn << reason(key, text, probability, "warning")
end
