require "test_helper"

class SandboxTest < ActiveSupport::TestCase
  test "the sandbox's reply becomes a Visit" do
    set_env("SANDBOX_TOKEN" => "sandbox-token")
    stub_request(:post, ServiceStubs::SANDBOX_VISIT)
      .with(body: { url: "https://x.test/" }.to_json, headers: { "Authorization" => "Bearer sandbox-token" })
      .to_return(status: 200, body: {
        final_url: "https://x.test/login", redirects: ["https://x.test/", "https://x.test/login"], title: "Sign in", text: "Hello",
        forms: { password: true, card: false, actions: ["https://user:pw@collect.example.com/post?x=1", "javascript:void(0)"] },
        saved_downloads: ["readme.txt"], file_responses: [["setup", "application/x-msdownload"]],
        screenshot: Base64.strict_encode64(ServiceStubs::JPEG),
      }.to_json)

    visit = Sandbox.visit("https://x.test/")
    assert_equal ["https://x.test/login", "Sign in", true], [visit.final_url, visit.title, visit.forms[:password]]
    assert_equal ["example.com"], visit.form_action_domains
    assert_equal "setup.exe", visit.download_filename # the risky file, not the harmless one saved first
    assert_equal ServiceStubs::JPEG, visit.screenshot
  end

  test "failures come back in plain words" do
    stub_request(:post, ServiceStubs::SANDBOX_VISIT)
      .to_return(status: 422, body: { error: "points to a private or blocked network address" }.to_json)
      .then.to_return(status: 503, body: { error: "the sandbox isn't responding" }.to_json)
      .then.to_return(status: 401, body: { error: "unauthorized" }.to_json)
      .then.to_return(status: 502, body: "<html>Bad gateway</html>")
      .then.to_timeout
      .then.to_raise(Errno::ECONNREFUSED)

    messages = Array.new(6) { assert_raises(Sandbox::Error) { Sandbox.visit("https://x.test/") }.message }
    assert_equal ["points to a private or blocked network address"] + [Sandbox::DOWN] * 5, messages
  end
end
