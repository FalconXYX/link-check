require "test_helper"

class VerdictTest < ActiveSupport::TestCase
  def decide(url, facts = {}, answers = nil)
    Verdict.decide(organization: organizations(:acme), signals: UrlSignals.new(url), final_signals: nil, facts:, answers:)
  end

  def texts(result) = result.reasons.map { |reason| reason[:text] }

  test "the phishing list, company look-alikes and risky downloads are dangerous" do
    assert_equal "dangerous", decide("https://evil.test/", feed_hit: true).verdict
    lookalike = decide("https://acme-c0rp.test/", company_lookalike: "acme-corp.test")
    assert_equal "dangerous", lookalike.verdict
    assert_equal ["acme-c0rp.test imitates your company's domain acme-corp.test"], texts(lookalike)
    assert_equal "dangerous", decide("https://files.test/", download_filename: "invoice.pdf.exe. ").verdict
    assert_equal "suspicious", decide("https://files.test/", download_filename: "report.pdf").verdict
  end

  test "a brand's page on someone else's site that asks for a password is dangerous; on a country domain with its name it warns" do
    phish = decide("https://secure-login.test/", {}, decision_answers(brand: "paypal", login: 0.95))
    assert_equal "dangerous", phish.verdict
    assert_includes texts(phish), "Looks like a PayPal page, but secure-login.test doesn't belong to PayPal"
    assert_equal "suspicious", decide("https://paypal.es/", {}, decision_answers(brand: "paypal", login: 0.95)).verdict
    assert_equal "dangerous", decide("https://news.test/", {}, decision_answers(overall: 2.8)).verdict
    assert_equal "safe", decide("https://news.test/", {}, decision_answers).verdict
  end

  test "without Gemini's answers the sandbox facts still decide" do
    assert_equal "suspicious", decide("https://y.test/", password_field: true, analysis_missing: true).verdict
    assert_equal "safe", decide("https://plain.test/", analysis_missing: true).verdict
    failed = decide("https://gone.test/", visit_error: "the site couldn't be reached")
    assert_equal ["Couldn't be opened in the sandbox: the site couldn't be reached"], texts(failed)
  end
end
