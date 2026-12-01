require "test_helper"

class LinkCheckTest < ActiveSupport::TestCase
  STORAGE = "https://supabase.test/storage/v1/object/screenshots"

  setup do
    @acme = organizations(:acme)
    stub_request(:get, /rdap\.org/).to_return(status: 404)
    set_env("SUPABASE_URL" => "https://supabase.test", "SUPABASE_SECRET_KEY" => "sb_secret_test")
  end

  test "a sandbox visit and Gemini's answers make a saved check, with its screenshot in Storage" do
    stub_sandbox(url: "http://m365-login.secure-docs.test/", password: true)
    stub_decisions(brand: "microsoft", login: 0.95, overall: 2.8)
    stub_request(:post, %r{\A#{STORAGE}/}).to_return(status: 200, body: "{}")

    check = LinkCheck.run(organization: @acme, url: "http://m365-login.secure-docs.test/?u=me@acme.com", trigger: "navigation")
    assert_equal "dangerous", check.verdict
    assert_equal "#{@acme.id}/#{check.id}.jpg", check.reload.screenshot_path
    assert_requested(:post, "#{STORAGE}/#{@acme.id}/#{check.id}.jpg", body: ServiceStubs::JPEG,
                     headers: { "apikey" => "sb_secret_test", "Authorization" => "Bearer sb_secret_test", "Content-Type" => "image/jpeg", "x-upsert" => "true" })
    # The query string stays private.
    assert_requested(:post, DecisionsClient::ENDPOINT.to_s) { |request| !request.body.include?("me@acme.com") }
  end

  test "a company look-alike or a listed phishing site is blocked without a visit, however long the link" do
    FeedEntry.create!(host: "known-phish.test", source: "test")
    %w[https://acme-c0rp.test/login https://known-phish.test/login].each do |url|
      check = LinkCheck.run(organization: @acme, url: "#{url}?q=#{"|" * 10_000}", trigger: "link")
      assert_equal ["dangerous", 8_192], [check.verdict, check.url.length]
    end
    assert_not_requested :post, ServiceStubs::SANDBOX_VISIT
  end

  test "NUL characters from a page, which Postgres can't store, don't stop the check" do
    stub_request(:post, ServiceStubs::SANDBOX_VISIT)
      .to_return(status: 200, body: { final_url: "https://files.test/", title: "Files\u0000", text: "Hi\u0000", forms: {},
                                       file_responses: [["setup\u0000.exe", "application/octet-stream"]], screenshot: "" }.to_json)
      .then.to_return(status: 422, body: { error: "Error: \u0000page script failed" }.to_json)
    stub_decisions

    check = LinkCheck.run(organization: @acme, url: "https://files.test/", trigger: "navigation")
    assert_equal ["dangerous", "Files", "setup.exe"], [check.verdict, check.page_title, check.download_filename]
    check = LinkCheck.run(organization: @acme, url: "https://files.test/", trigger: "navigation")
    assert_equal ["suspicious", "Error: page script failed"], [check.verdict, check.sandbox_error]
  end

  test "when the sandbox can't open the site, or Gemini fails, the Ruby rules decide" do
    stub_request(:post, ServiceStubs::SANDBOX_VISIT).to_return(status: 422, body: { error: "the site couldn't be reached" }.to_json)
    check = LinkCheck.run(organization: @acme, url: "https://gone.test/", trigger: "navigation")
    assert_equal ["suspicious", "the site couldn't be reached"], [check.verdict, check.sandbox_error]
    refute check.api_payload[:trust]

    stub_sandbox(url: "https://y.test/", password: true, actions: ["https://collect.test/submit"])
    stub_request(:post, DecisionsClient::ENDPOINT.to_s).to_return(status: 429, body: "{}")
    stub_request(:post, %r{\A#{STORAGE}/}).to_return(status: 200, body: "{}")
    check = LinkCheck.run(organization: @acme, url: "https://y.test/", trigger: "navigation")
    assert_equal ["suspicious", "rate_limited"], [check.verdict, check.decisions_error]
  end

  test "every check runs fresh, and a failed screenshot upload still saves and answers it" do
    stub_sandbox(url: "https://plain.test/")
    stub_decisions
    stub_request(:post, %r{\A#{STORAGE}/}).to_return(status: 500, body: "{}")

    2.times do
      check = LinkCheck.run(organization: @acme, url: "https://plain.test/", trigger: "navigation")
      assert_equal "safe", check.verdict
      assert check.api_payload[:trust]
      assert_nil check.reload.screenshot_path
    end
    assert_requested :post, ServiceStubs::SANDBOX_VISIT, times: 2
  end
end
