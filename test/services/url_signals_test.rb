require "test_helper"

class UrlSignalsTest < ActiveSupport::TestCase
  test "only web links with a host are checked" do
    assert_equal "https://example.com/A?q=1", UrlSignals.normalize("  HTTPS://Example.COM/A?q=1 ")
    %w[javascript:alert(1) data:text/html,hi about:blank ftp://files.test/ https:///no-host].each do |link|
      assert_raises(URI::InvalidURIError, link) { UrlSignals.normalize(link) }
    end
  end

  test "company look-alikes, never the company's own sites" do
    acme = organizations(:acme)
    assert_equal "acme-corp.test", UrlSignals.new("https://acme-c0rp.test/login").company_lookalike(acme)
    assert_equal "acme-corp.test", UrlSignals.new("https://acme-corp.test.sso-verify.example/").company_lookalike(acme)
    assert_nil UrlSignals.new("https://login.acme-corp.test/").company_lookalike(acme)
    assert_nil UrlSignals.new("https://example.com/").company_lookalike(acme)
  end

  test "brand look-alikes, never the brand's own sites or a platform's own name" do
    assert_equal "paypal", UrlSignals.new("https://paypa1-secure.com/").brand_lookalike&.key
    assert_equal "paypal", UrlSignals.new("https://paypal-login.sharepoint.com/").brand_lookalike&.key
    assert_nil UrlSignals.new("https://www.paypal.com/signin").brand_lookalike
    assert_nil UrlSignals.new("https://contoso.sharepoint.com/").brand_lookalike
  end
end
