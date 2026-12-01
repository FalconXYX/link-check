# Who is signed in to the dashboard: Supabase Auth's user for an access token, asked of Supabase
# itself, so a signed-out or revoked session stops working at once.
module SupabaseAuth
  module_function

  # The user's id, or nil when the token isn't a live session.
  def user_id(token)
    return if token.blank?

    uri = URI("#{ENV.fetch("SUPABASE_URL").chomp("/")}/auth/v1/user")
    response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: 5, read_timeout: 10) do |http|
      http.get(uri.request_uri, "apikey" => ENV.fetch("SUPABASE_PUBLISHABLE_KEY"), "Authorization" => "Bearer #{token}")
    end
    return unless response.is_a?(Net::HTTPSuccess)

    JSON.parse(response.body)["id"].presence
  rescue JSON::ParserError
    nil
  end
end
