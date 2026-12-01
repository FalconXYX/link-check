# Detects domains that imitate a brand's domain or the company's own domains.
module Lookalike
  CONFUSABLES = { "rn" => "m", "vv" => "w", "cl" => "d", "0" => "o", "1" => "l", "3" => "e", "4" => "a", "5" => "s", "7" => "t", "8" => "b", "@" => "a", "$" => "s" }.freeze
  # Cyrillic, Greek and Latin letters that look like plain Latin ones, so "асme" reads as "acme".
  HOMOGLYPHS = {
    "а" => "a", "с" => "c", "ԁ" => "d", "е" => "e", "һ" => "h", "і" => "i", "ј" => "j", "ӏ" => "l", "о" => "o",
    "р" => "p", "ԛ" => "q", "ѕ" => "s", "у" => "y", "ү" => "y", "ԝ" => "w", "х" => "x",
    "α" => "a", "ϲ" => "c", "ι" => "i", "ν" => "v", "ο" => "o", "ρ" => "p", "ɑ" => "a", "ɡ" => "g", "ı" => "i",
  }.freeze
  HOMOGLYPH_FROM = HOMOGLYPHS.keys.join.freeze
  HOMOGLYPH_TO = HOMOGLYPHS.values.join.freeze

  module_function

  # Label of a registrable domain without its public suffix: "acme-corp.co.uk" -> "acme-corp".
  def label(domain)
    parsed = PublicSuffix.parse(domain.to_s.downcase, ignore_private: true)
    parsed.sld.to_s
  rescue PublicSuffix::Error
    domain.to_s.downcase.split(".").first.to_s
  end

  # A host in Unicode, or unchanged when its punycode is invalid ("xn--zz.example").
  def unicode(text)
    SimpleIDN.to_unicode(text.to_s.downcase)
  rescue StandardError
    text.to_s.downcase
  end

  def skeleton(text)
    out = unicode(text).unicode_normalize(:nfkd).gsub(/\p{Mn}/, "").tr(HOMOGLYPH_FROM, HOMOGLYPH_TO)
    CONFUSABLES.each { |from, to| out = out.gsub(from, to) }
    out.delete("-_.")
  end

  # True when `domain` is not `target` but looks like it.
  def imitates?(domain, target)
    return false if domain.blank? || target.blank? || domain == target

    similar?(label(domain), label(target))
  end

  # True when a name reads as the target name once look-alike characters are folded, or, for
  # longer names, is a typo or two away from it.
  def similar?(name, target) = similar_skeletons?(skeleton(name), skeleton(target))

  def similar_skeletons?(a, b)
    return false if b.length < 4
    return true if a == b
    return false if b.length < 6

    limit = b.length >= 9 ? 2 : 1
    (a.length - b.length).abs <= limit && distance(a, b) <= limit
  end

  # A brand keyword inside someone else's domain, e.g. "paypal-secure-login.com".
  def contains_keyword?(text, keyword) = keyword_match?(keyword_index(text), keyword, skeleton(keyword))

  # The skeletons of a host's parts and of the whole host, to match many keywords against.
  def keyword_index(text)
    text = unicode(text)
    [text.split(/[.\-_]/).map { |token| skeleton(token) }.reject(&:empty?), skeleton(text)]
  end

  # A whole part of the host ("fedex" in fedex-track.com). Keywords of 6+ letters also count at the
  # start of a part ("icloudverify") and as written anywhere in the host. The folded form only counts
  # in a part: anywhere, "icloud" (folded "idoud") would match every "...icloud" word, such as
  # multicloud. Shorter keywords start ordinary names too often (adobegallery, fedexforum).
  def keyword_match?((tokens, whole), keyword, target)
    long = keyword.length >= 6
    tokens.any? { |token| token == target || (long && token.start_with?(target)) } || (long && whole.include?(keyword))
  end

  # Damerau-Levenshtein (optimal string alignment) distance.
  def distance(a, b)
    rows = Array.new(a.length + 1) { |i| Array.new(b.length + 1) { |j| i.zero? ? j : (j.zero? ? i : 0) } }
    (1..a.length).each do |i|
      (1..b.length).each do |j|
        cost = a[i - 1] == b[j - 1] ? 0 : 1
        rows[i][j] = [rows[i - 1][j] + 1, rows[i][j - 1] + 1, rows[i - 1][j - 1] + cost].min
        if i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1]
          rows[i][j] = [rows[i][j], rows[i - 2][j - 2] + 1].min
        end
      end
    end
    rows[a.length][b.length]
  end
end
