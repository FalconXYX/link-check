require "test_helper"

class ApiTest < ActionDispatch::IntegrationTest
  setup do
    @acme = organizations(:acme)
    @headers = { "Authorization" => "Bearer #{@acme.api_key}", "X-Device-Id" => "device-1", "X-Device-Label" => "Ana%E2%80%99s%20laptop" }
    stub_request(:get, /rdap\.org/).to_return(status: 404)
  end

  test "a wrong organization key gets bad_key" do
    get "/api/v1/config", headers: { "Authorization" => "Bearer not-a-key" }
    assert_response :unauthorized
    assert_equal({ "error" => "bad_key" }, response.parsed_body)
    post "/api/v1/checks", params: { url: "https://x.test/" }, as: :json
    assert_response :unauthorized
  end

  test "config lists what the extension needs" do
    get "/api/v1/config", headers: @headers
    assert_response :success
    assert_equal({ "organization" => "Acme Corp", "allowlist" => ["partner-portal.test"], "protected_domains" => ["acme-corp.test"],
                   "trust_days" => 7 }, response.parsed_body.except("user_content_hosts"))
    assert_includes response.parsed_body["user_content_hosts"], "sharepoint.com"

    get "/up"
    assert_response :success
  end

  test "a check answers with its verdict and records the device" do
    stub_sandbox(url: "https://plain.test/")
    stub_decisions
    post "/api/v1/checks", params: { url: "https://plain.test/", trigger: "link" }, headers: @headers, as: :json
    assert_response :success
    body = response.parsed_body
    assert_equal %w[domain host id reasons score trust verdict], body.keys.sort
    assert_equal ["safe", true], body.values_at("verdict", "trust")
    check = Check.find(body["id"])
    assert_equal ["link", "Ana’s laptop"], [check.trigger, check.device.label]

    post "/api/v1/checks", params: { url: "javascript:alert(1)" }, headers: @headers, as: :json
    assert_response :unprocessable_entity
    assert_equal({ "error" => "invalid_url" }, response.parsed_body)
  end

  test "open anyway is recorded only from the check's own device" do
    device = @acme.devices.create!(uid: "device-1")
    check = @acme.checks.create!(device:, url: "https://odd.test/", host: "odd.test", verdict: "suspicious")
    post "/api/v1/checks/#{check.id}/override", headers: @headers.merge("X-Device-Id" => "device-2")
    assert_response :not_found
    assert_equal({ "error" => "not_found" }, response.parsed_body)

    post "/api/v1/checks/#{check.id}/override", headers: @headers
    assert_equal({ "ok" => true }, response.parsed_body)
    assert check.reload.overridden_at
  end
end
