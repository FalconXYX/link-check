require "test_helper"

class CronTest < ActionDispatch::IntegrationTest
  STORAGE = "https://supabase.test/storage/v1/object/screenshots"
  CRON = { "Authorization" => "Bearer cron-secret" }.freeze

  setup { set_env("CRON_SECRET" => "cron-secret") }

  test "the daily job needs the cron secret" do
    get "/cron/daily", headers: { "Authorization" => "Bearer wrong" }
    assert_response :unauthorized
    get "/cron/daily"
    assert_response :unauthorized
  end

  test "the daily job clears 30-day-old screenshots and refreshes the phishing list, each even when the other fails" do
    set_env("SUPABASE_URL" => "https://supabase.test", "SUPABASE_SECRET_KEY" => "sb_secret_test")
    acme = organizations(:acme)
    old = acme.checks.create!(url: "https://old.test/", host: "old.test", verdict: "safe", created_at: 31.days.ago,
                              screenshot_path: "#{acme.id}/1.jpg", text_excerpt: "Hello")
    recent = acme.checks.create!(url: "https://new.test/", host: "new.test", verdict: "safe", screenshot_path: "#{acme.id}/2.jpg")
    stub_request(:get, FeedEntry::SOURCE_URL).to_return(status: 200, body: Array.new(1200) { |i| "phish#{i}.example" }.join("\n"))
    stub_request(:delete, STORAGE).to_return(status: 500, body: "{}").then.to_return(status: 200, body: "[]")

    get "/cron/daily", headers: CRON
    assert_response :internal_server_error
    assert_match "ScreenshotCleanup", response.parsed_body["errors"].join
    assert_equal 1200, FeedEntry.count
    assert old.reload.screenshot_path # tried again tomorrow

    get "/cron/daily", headers: CRON
    assert_equal({ "purged" => 1, "feed_hosts" => 1200 }, response.parsed_body)
    assert_requested :delete, STORAGE, body: { prefixes: ["#{acme.id}/1.jpg"] }.to_json, times: 2
    assert_equal [nil, nil], [old.reload.screenshot_path, old.text_excerpt]
    assert_equal "#{acme.id}/2.jpg", recent.reload.screenshot_path
  end
end
