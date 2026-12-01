# Measures detection on live data and picks thresholds.
#   Phishing: phishunt.io feed (CC0, hourly, live phishing links)
#   Legitimate: Tranco ranks 10,001-60,000 (real sites that aren't on the trusted top-10k list)
# The phishing-feed lookup is off, so the sandbox + Gemini + Ruby checks must catch it themselves.
# Checks go to the development database (compose.dev.yml); screenshots are never stored.
#
#   docker compose -f compose.dev.yml run --rm -e GEMINI_API_KEY -e SANDBOX_URL=https://link-check-sandbox.vercel.app \
#     -e SANDBOX_TOKEN -e N=500 web bin/rails db:prepare eval:run     # resumable; results in tmp/eval/
#   docker compose -f compose.dev.yml run --rm web bin/rails eval:report eval:tune
namespace :eval do
  ORG_NAME = "Evaluation".freeze
  RESULTS = -> { Rails.root.join("tmp/eval/results.jsonl") }

  # Its Gemini key is the server's (GEMINI_API_KEY), so nothing secret is stored.
  def eval_org
    Organization.find_or_create_by!(name: ORG_NAME) do |org|
      org.owner_id = SecureRandom.uuid
      org.protected_domains = "acme-corp.test"
    end
  end

  def tranco_sites(range)
    require "zip"
    uri = URI("https://tranco-list.eu/top-1m.csv.zip")
    response = Net::HTTP.get_response(uri)
    response = Net::HTTP.get_response(uri = URI.join(uri, response["location"])) while response.is_a?(Net::HTTPRedirection)
    csv = Zip::InputStream.open(StringIO.new(response.body)) { |io| io.get_next_entry && io.read }
    csv.each_line.drop(range.begin - 1).first(range.size).map { |line| line.split(",", 2).last.strip }
  end

  desc "Run the pipeline on live phishing and unfamiliar legitimate sites"
  task run: :environment do
    ENV.delete("SUPABASE_URL") # screenshots of live phishing pages stay out of Storage
    n = Integer(ENV.fetch("N", 500))
    org = eval_org
    raise "Set GEMINI_API_KEY" if org.gemini_key.blank?

    phishing = Net::HTTP.get(URI("https://phishunt.io/feed.txt")).lines.map(&:strip).grep(%r{\Ahttps?://}).uniq
    phishing = phishing.sample([n, phishing.size].min, random: Random.new(42))
    benign = tranco_sites(10_001..60_000).sample(n, random: Random.new(7)).map { |domain| "https://#{domain}/" }

    out = RESULTS.call
    FileUtils.mkdir_p(out.dirname)
    done = out.exist? ? out.readlines.map { |line| JSON.parse(line)["url"] }.to_set : Set.new
    queue = Queue.new
    (phishing.map { |url| [url, "phishing"] } + benign.map { |url| [url, "legitimate"] }).shuffle(random: Random.new(1)).each do |item|
      queue << item unless done.include?(item.first)
    end
    total = queue.size
    puts "Checking #{total} links (#{done.size} already done)"
    mutex = Mutex.new
    count = 0

    Array.new(Integer(ENV.fetch("THREADS", 4))) do
      Thread.new do
        while (item = (queue.pop(true) rescue nil))
          url, label = item
          record = { url:, label: }
          3.times do |attempt|
            check = LinkCheck.run(organization: org, url:, trigger: "link", use_feed: false)
            record.merge!(check_id: check.id, verdict: check.verdict, sandbox_error: check.sandbox_error, decisions_error: check.decisions_error)
            break unless check.decisions_error == "rate_limited"

            check.destroy
            sleep 20 * (attempt + 1)
          rescue StandardError => e
            record.merge!(error: e.message.truncate(200))
            break
          end
          mutex.synchronize do
            out.open("a") { |file| file.puts(record.to_json) }
            count += 1
            puts "#{count}/#{total} #{label.ljust(10)} #{record[:verdict] || record[:error]}  #{url.truncate(80)}" if (count % 25).zero? || count == total
          end
        end
      end
    end.each(&:join)
  end

  def evaluate(rows, thresholds = {}, checks = nil)
    org = eval_org
    checks ||= Check.where(id: rows.filter_map { |row| row["check_id"] }).index_by(&:id)
    rows.filter_map do |row|
      check = checks[row["check_id"]]
      next unless check && check.sandbox_error.blank? && check.answers.present?

      facts = check.signals.to_h.symbolize_keys
      facts[:brand_lookalike] = Brands.find(facts[:brand_lookalike]) if facts[:brand_lookalike]
      final = check.final_url.to_s.start_with?("http") ? UrlSignals.new(check.final_url) : nil
      result = Verdict.decide(organization: org, signals: UrlSignals.new(check.url), final_signals: final, facts:, answers: check.answers, thresholds:)
      [row["label"], result.verdict]
    end
  end

  def summarize(pairs)
    by = pairs.group_by(&:first).transform_values { |list| list.map(&:last).tally }
    rate = ->(label, verdicts) { total = by[label]&.values&.sum.to_i; total.zero? ? 0.0 : (verdicts.sum { |v| by[label][v].to_i } * 100.0 / total) }
    {
      phishing: by["phishing"]&.values&.sum.to_i,
      legitimate: by["legitimate"]&.values&.sum.to_i,
      phishing_blocked: rate.call("phishing", %w[dangerous]),
      phishing_flagged: rate.call("phishing", %w[dangerous suspicious]),
      legit_blocked: rate.call("legitimate", %w[dangerous]),
      legit_flagged: rate.call("legitimate", %w[dangerous suspicious]),
    }
  end

  desc "Write tmp/eval/report.md from the last run"
  task report: :environment do
    rows = RESULTS.call.readlines.map { |line| JSON.parse(line) }
    s = summarize(evaluate(rows))
    failed = rows.select { |row| row["sandbox_error"].present? }.group_by { |row| row["label"] }
    not_loaded = failed.sort.map do |label, list|
      reasons = list.map { |row| row["sandbox_error"] }.tally.sort_by { -_2 }.map { |why, n| "#{n} #{why}" }
      "- #{list.size} #{label}: #{reasons.join("; ")}"
    end
    gemini_errors = rows.filter_map { |row| row["decisions_error"] }.tally
    report = <<~MD
      # Link Check evaluation (#{Date.current})

      Links checked: #{rows.size} (#{rows.count { |r| r["label"] == "phishing" }} phishing from phishunt.io, #{rows.count { |r| r["label"] == "legitimate" }} legitimate from Tranco 10k-60k).
      Scored: #{s[:phishing]} phishing and #{s[:legitimate]} legitimate pages that loaded in the sandbox and got Gemini answers.
      Didn't load in the sandbox:
      #{not_loaded.join("\n")}
      Gemini errors: #{gemini_errors.presence || "none"}
      Thresholds: #{Verdict::THRESHOLDS.slice(:overall_dangerous, :overall_suspicious, :download_lure_overall).inspect}

      | | Blocked (dangerous) | Warned or blocked |
      |---|---|---|
      | Phishing caught | #{s[:phishing_blocked].round(1)}% | #{s[:phishing_flagged].round(1)}% |
      | Legitimate sites hit (false alarms) | #{s[:legit_blocked].round(1)}% | #{s[:legit_flagged].round(1)}% |
    MD
    Rails.root.join("tmp/eval/report.md").write(report)
    puts report
  end

  desc "Try threshold combinations on the recorded answers"
  task tune: :environment do
    rows = RESULTS.call.readlines.map { |line| JSON.parse(line) }
    checks = Check.where(id: rows.filter_map { |row| row["check_id"] }).index_by(&:id)
    grid = [2.3, 2.4, 2.5, 2.6].product([1.5, 1.8, 2.0, 2.2], [0.0, 1.0, 1.5], [0.5, 0.6, 0.7])
    results = grid.filter_map do |dangerous, suspicious, lure, brand|
      next if suspicious >= dangerous

      t = { overall_dangerous: dangerous, overall_suspicious: suspicious, download_lure_overall: lure, brand_confidence: brand }
      [t, summarize(evaluate(rows, t, checks))]
    end
    line = ->(t, s) { "#{t.inspect}\n  phishing caught #{s[:phishing_flagged].round(1)}% (blocked #{s[:phishing_blocked].round(1)}%), legitimate warned #{s[:legit_flagged].round(1)}% (blocked #{s[:legit_blocked].round(1)}%)" }
    rank = ->((_, s)) { [s[:phishing_flagged], s[:phishing_blocked], -s[:legit_flagged], -s[:legit_blocked]] }
    ok = results.select { |_, s| s[:legit_blocked] <= 1.0 && s[:legit_flagged] <= 6.0 }
    puts ok.any? ? "Best sets with legitimate sites blocked <= 1% and warned <= 6%:" : "No set keeps legitimate warnings at or under 6%."
    ok.max_by(3, &rank).each { |t, s| puts line.call(t, s) }
    puts "\nBest set for each 'suspicious' cut-off (legitimate blocked <= 1%):"
    results.select { |_, s| s[:legit_blocked] <= 1.0 }.group_by { |t, _| t[:overall_suspicious] }.sort.each do |_, sets|
      puts line.call(*sets.max_by(&rank))
    end
  end
end
