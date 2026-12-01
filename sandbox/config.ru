# frozen_string_literal: true

require "json"
require "rack"
require_relative "visit"

# POST /visit {"url": "https://…"} with "Authorization: Bearer $SANDBOX_TOKEN" opens the link and
# answers with what the page showed (see Visit.run). A visit that fails because of the site answers
# 422 with {"error": "…"}; a broken browser answers 503. GET /up answers "ok".
class SandboxApp
  JSON_TYPE = { "content-type" => "application/json" }.freeze
  # Rails sends links of any length, percent-escaped ("|" becomes "%7C"). Past this the visit is
  # refused and the check comes back suspicious; web servers refuse far shorter addresses anyway.
  MAX_URL = 98_304

  def initialize(token)
    @token = token.to_s
  end

  def call(env)
    request = Rack::Request.new(env)
    return [200, { "content-type" => "text/plain" }, ["ok"]] if request.get? && request.path_info == "/up"
    return reply(404, error: "not found") unless request.post? && request.path_info == "/visit"
    return reply(401, error: "unauthorized") unless authorized?(env["HTTP_AUTHORIZATION"])

    url = requested_url(request)
    return reply(422, error: "invalid url") unless url.match?(%r{\Ahttps?://\S+\z}i) && url.length <= MAX_URL

    reply(200, Visit.run(url))
  rescue Visit::Failed => e
    reply(422, error: e.message)
  rescue Visit::Down => e
    reply(503, error: e.message)
  end

  private

  # Without a long token set, nobody can use the sandbox.
  def authorized?(header)
    @token.length >= 32 && Rack::Utils.secure_compare(header.to_s, "Bearer #{@token}")
  end

  def requested_url(request)
    JSON.parse(request.body&.read(MAX_URL * 2).to_s)["url"].to_s # room for JSON escapes such as "\/"
  rescue JSON::ParserError, NoMethodError, TypeError
    ""
  end

  def reply(status, body) = [status, JSON_TYPE, [JSON.generate(body)]]
end

run SandboxApp.new(ENV["SANDBOX_TOKEN"])
