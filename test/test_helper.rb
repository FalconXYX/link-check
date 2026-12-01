ENV["RAILS_ENV"] ||= "test"
# The tests empty their database, so they never take one from the environment.
ENV.delete("DATABASE_URL")
require_relative "../config/environment"
require "rails/test_help"
require "webmock/minitest"

WebMock.disable_net_connect!

# Canned replies from the sandbox service and the Gemini Decisions API.
module ServiceStubs
  SANDBOX_VISIT = "http://localhost:3900/visit"
  JPEG = "\xFF\xD8\xFF\xE0fake-jpeg".b

  def stub_sandbox(url:, password: false, actions: [])
    stub_request(:post, SANDBOX_VISIT).to_return(status: 200, body: {
      final_url: url, redirects: [url], title: "Test page", text: "Hello",
      forms: { password:, card: false, actions: }, saved_downloads: [], file_responses: [],
      screenshot: Base64.strict_encode64(JPEG),
    }.to_json)
  end

  def decision_answers(brand: "other", login: 0.05, overall: 0.2)
    {
      "brand" => { "type" => "choice", "choice" => brand, "confidence" => 0.9 },
      "asks_credentials" => { "type" => "noul", "noul" => login },
      "asks_payment" => { "type" => "noul", "noul" => 0.05 },
      "fake_verification" => { "type" => "noul", "noul" => 0.02 },
      "download_lure" => { "type" => "noul", "noul" => 0.02 },
      "addresses_ai" => { "type" => "noul", "noul" => 0.02 },
      "blank_or_gate" => { "type" => "noul", "noul" => 0.02 },
      "overall" => { "type" => "score", "score" => overall },
    }
  end

  def stub_decisions(**answers)
    stub_request(:post, DecisionsClient::ENDPOINT.to_s).to_return(status: 200, body: { answers: decision_answers(**answers) }.to_json)
  end
end

module ActiveSupport
  class TestCase
    include ServiceStubs

    fixtures :all

    # ENV changes made with set_env end with the test.
    def set_env(vars)
      @saved_env ||= {}
      vars.each do |key, value|
        @saved_env[key] = ENV[key] unless @saved_env.key?(key)
        ENV[key] = value
      end
    end

    teardown { @saved_env&.each { |key, value| ENV[key] = value } }
  end
end
