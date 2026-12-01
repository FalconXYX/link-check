require "test_helper"

class AdminTest < ActionDispatch::IntegrationTest
  ADMIN = "0b9f4a6e-2f6c-4e57-9d43-5d0b7a1c2e11"
  SIGNED_IN = { "Authorization" => "Bearer live-token" }.freeze

  # Supabase Auth knows one live session: live-token, for ADMIN.
  setup do
    set_env("SUPABASE_URL" => "https://supabase.test", "SUPABASE_PUBLISHABLE_KEY" => "sb_publishable_test")
    stub_request(:get, "https://supabase.test/auth/v1/user").to_return(status: 401, body: "{}")
    stub_request(:get, "https://supabase.test/auth/v1/user")
      .with(headers: { "Authorization" => "Bearer live-token", "apikey" => "sb_publishable_test" })
      .to_return(status: 200, body: { id: ADMIN }.to_json)
  end

  test "without a live session the admin is signed out; signed in without a company there are no settings" do
    get "/admin/settings", headers: { "Authorization" => "Bearer expired-token" }
    assert_response :unauthorized
    assert_equal({ "error" => "signed_out" }, response.parsed_body)
    patch "/admin/settings", params: { name: "x" }, as: :json
    assert_response :unauthorized

    get "/admin/settings", headers: SIGNED_IN
    assert_response :not_found
    assert_equal({ "error" => "no_organization" }, response.parsed_body)
  end

  test "sign-up creates the company once" do
    post "/admin/organization", params: { name: "  Globex  " }, headers: SIGNED_IN, as: :json
    assert_response :created
    organization = response.parsed_body["organization"]
    assert_equal ["Globex", "", false], organization.values_at("name", "allowlist", "gemini_key_set")
    assert_equal 36, organization["api_key"].length
    assert_equal [], response.parsed_body["notes"]

    post "/admin/organization", params: { name: "Globex again" }, headers: SIGNED_IN, as: :json
    assert_response :ok
    assert_equal organization["id"], response.parsed_body.dig("organization", "id")
    assert_equal 1, Organization.where(owner_id: ADMIN).count
  end

  test "settings save, keep the Gemini key when left blank, and say what was left out" do
    organization = Organization.create!(owner_id: ADMIN, name: "Globex", gemini_api_key: "saved-key")
    patch "/admin/settings", headers: SIGNED_IN, as: :json,
                             params: { allowlist: "partner.example\nacme", protected_domains: "https://www.globex.example/login", gemini_api_key: "" }
    assert_response :success
    body = response.parsed_body
    assert_equal ["partner.example", "globex.example", true], body["organization"].values_at("allowlist", "protected_domains", "gemini_key_set")
    assert_equal ["Left out “acme”: not a site address."], body["notes"]
    assert_equal "saved-key", organization.reload.gemini_api_key

    patch "/admin/settings", params: { name: "", gemini_api_key: "new-key" }, headers: SIGNED_IN, as: :json
    assert_response :unprocessable_entity
    assert_equal({ "error" => "invalid", "messages" => ["Name can't be blank"] }, response.parsed_body)
    assert_equal "saved-key", organization.reload.gemini_api_key
  end
end
