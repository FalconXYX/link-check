# Minimal REST client for the Gemini Decisions API (there is no Ruby SDK).
# POST https://generativelanguage.googleapis.com/v1beta/decisions
class DecisionsClient
  ENDPOINT = URI("https://generativelanguage.googleapis.com/v1beta/decisions")
  MODEL = "gemini-decision-1"
  SAFETY_CODES = %w[safety prohibited_content blocklist image_safety content_blocked].freeze

  class Error < StandardError
    attr_reader :code

    def initialize(code, message = code)
      @code = code
      super(message)
    end
  end

  def initialize(api_key:, open_timeout: 3, read_timeout: 10)
    raise Error.new("no_key", "No Gemini API key configured") if api_key.blank?

    @api_key = api_key
    @open_timeout = open_timeout
    @read_timeout = read_timeout
  end

  # Returns { "answers" => {...}, "usage" => {...} }.
  def decide(input:, questions:)
    response = post({ model: MODEL, input:, questions: })
    body = parse(response.body)

    case response
    when Net::HTTPSuccess
      block = body.dig("prompt_feedback", "block_reason")
      raise Error.new("blocked", block) if block.present?

      { "answers" => body.fetch("answers", {}), "usage" => body["usage"] }
    when Net::HTTPTooManyRequests then raise Error.new("rate_limited", body.dig("error", "message").to_s)
    when Net::HTTPUnauthorized, Net::HTTPForbidden then raise Error.new("bad_key", body.dig("error", "message").to_s)
    when Net::HTTPBadRequest
      code = body.dig("error", "code").to_s
      message = body.dig("error", "message") || response.body.to_s[0, 300]
      # Google answers an unknown or expired key with a 400 whose details say API_KEY_INVALID.
      raise Error.new("bad_key", message) if Array(body.dig("error", "details")).any? { |detail| detail.to_h["reason"].to_s.start_with?("API_KEY_") }
      raise Error.new(SAFETY_CODES.include?(code) ? "blocked" : "bad_request", message)
    else
      raise Error.new("http_#{response.code}", response.body.to_s[0, 300])
    end
  rescue Timeout::Error, SocketError, SystemCallError, OpenSSL::SSL::SSLError, IOError, Net::HTTPBadResponse, Net::ProtocolError => e
    raise Error.new("unreachable", e.message)
  end

  private

  def post(payload)
    request = Net::HTTP::Post.new(ENDPOINT, "Content-Type" => "application/json", "x-goog-api-key" => @api_key)
    request.body = JSON.generate(payload)
    Net::HTTP.start(ENDPOINT.host, ENDPOINT.port, use_ssl: true, open_timeout: @open_timeout, read_timeout: @read_timeout) do |http|
      http.request(request)
    end
  end

  def parse(text)
    JSON.parse(text.to_s)
  rescue JSON::ParserError
    {}
  end
end
