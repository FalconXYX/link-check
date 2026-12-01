# Checks one link for one organization: instant checks, then a sandbox visit plus one
# Decisions API call, then a verdict. The employee's browser is never involved. Every check
# runs fresh.
class LinkCheck
  def self.run(...) = new(...).run

  # use_feed: false is for evaluation, so detection is measured without the phishing list.
  def initialize(organization:, url:, trigger:, device: nil, use_feed: true)
    @use_feed = use_feed
    @organization = organization
    @device = device
    @trigger = trigger
    @url = UrlSignals.normalize(url)
    @signals = UrlSignals.new(@url)
  end

  def run
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    facts = instant_facts
    visit = nil
    final_signals = @signals
    answers = nil
    decisions_error = nil

    unless facts[:feed_hit] || facts[:company_lookalike] || @signals.protected_for?(@organization)
      begin
        visit = Sandbox.visit(@url)
        final_signals = web_signals(visit.final_url) || @signals
        facts.merge!(visit_facts(visit, final_signals, facts))
        answers, decisions_error = ask_gemini(visit, final_signals)
        facts[:safety_blocked] = decisions_error == "blocked"
        facts[:analysis_missing] = answers.blank? && decisions_error != "blocked"
      rescue Sandbox::Error => e
        facts[:visit_error] = e.message
      end
    end

    result = Verdict.decide(organization: @organization, signals: @signals, final_signals:, facts:, answers:)
    save(result, facts:, visit:, final_signals:, answers:, decisions_error:, started:)
  end

  private

  def instant_facts
    {
      feed_hit: @use_feed && FeedEntry.listed?(@url, @signals.host),
      company_lookalike: @signals.company_lookalike(@organization),
      brand_lookalike: @signals.brand_lookalike,
      domain_age_days: DomainAge.days(@signals.domain),
    }
  end

  # After a redirect to another domain, the link's own warning signs still count: phishing links
  # often send scanners somewhere harmless. The youngest of the two domains sets the age.
  def visit_facts(visit, final_signals, instant)
    form_domains = visit.form_action_domains - [final_signals.domain]
    facts = {
      download_filename: visit.download_filename,
      password_field: visit.forms[:password] == true,
      card_field: visit.forms[:card] == true,
      form_posts_to: form_domains.first,
    }
    return facts if final_signals.domain == @signals.domain

    facts[:redirected_to] = final_signals.host
    ages = { @signals.unicode_host => instant[:domain_age_days], final_signals.unicode_host => DomainAge.days(final_signals.domain) }
    youngest = ages.compact.min_by(&:last)
    facts[:domain_age_host], facts[:domain_age_days] = youngest if youngest
    if !instant[:brand_lookalike] && (brand = final_signals.brand_lookalike)
      facts[:brand_lookalike] = brand
      facts[:brand_lookalike_host] = final_signals.unicode_host
    end
    if !instant[:company_lookalike] && (target = final_signals.company_lookalike(@organization))
      facts[:company_lookalike] = target
      facts[:company_lookalike_host] = final_signals.unicode_host
    end
    facts[:feed_hit] = true if @use_feed && FeedEntry.listed?(visit.final_url, final_signals.host)
    facts
  end

  # The final page's address when it is a web page, not about:blank (a download), blob: or data:.
  def web_signals(url)
    UrlSignals.new(url) if url.to_s.match?(%r{\Ahttps?://}i)
  rescue URI::InvalidURIError
    nil
  end

  def ask_gemini(visit, final_signals)
    client = DecisionsClient.new(api_key: @organization.gemini_key)
    input = [
      { type: "image", data: Base64.strict_encode64(visit.screenshot), mime_type: "image/jpeg", resolution: "low" },
      { type: "text", text: PageQuestions.page_text(visit, @signals, final_signals) },
    ]
    response = client.decide(input:, questions: PageQuestions.build(organization: @organization, host: final_signals.host))
    [response["answers"], nil]
  rescue DecisionsClient::Error => e
    Rails.logger.warn("[LinkCheck] Decisions API #{e.code}: #{e.message}")
    [nil, e.code]
  rescue StandardError => e
    # The verdict still comes from the sandbox facts, with the analysis marked as missing.
    Rails.logger.error("[LinkCheck] Decisions API call failed: #{e.class}: #{e.message}")
    [nil, "error"]
  end

  def save(result, facts:, visit:, final_signals:, answers:, decisions_error:, started:)
    check = @organization.checks.create!(
      device: @device,
      trigger: @trigger,
      # The verdict comes from the whole link; a padded one is stored cut short so it can't fill the database.
      url: @url.truncate(8_192),
      host: @signals.host,
      domain: @signals.domain,
      final_url: visit&.final_url,
      verdict: result.verdict,
      score: result.score,
      reasons: result.reasons,
      signals: facts.transform_values { |value| value.respond_to?(:key) ? value.key : value },
      answers: answers,
      redirects: visit&.redirects,
      page_title: visit&.title.to_s.squish.truncate(250).presence,
      text_excerpt: visit&.text.to_s.squish.truncate(2000).presence,
      download_filename: visit&.download_filename,
      sandbox_error: facts[:visit_error],
      decisions_error:,
      duration_ms: ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round,
    )
    store_screenshot(check, visit.screenshot) if visit&.screenshot.present?
    check
  end

  # The object path carries the check's id, so the check is saved first.
  def store_screenshot(check, jpeg)
    path = ScreenshotStore.path_for(check)
    check.update_column(:screenshot_path, path) if ScreenshotStore.upload(path, jpeg)
  rescue StandardError => e
    # The employee still gets the verdict; the dashboard shows the check without a screenshot.
    Rails.logger.error("[LinkCheck] screenshot upload failed: #{e.class}: #{e.message}")
  end
end
