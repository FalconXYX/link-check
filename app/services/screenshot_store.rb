# Sandbox screenshots in Supabase Storage: the private "screenshots" bucket, one object per check at
# "<organization id>/<check id>.jpg". The dashboard shows them through signed URLs. Without
# SUPABASE_URL (unit tests, the evaluation run) nothing is stored.
module ScreenshotStore
  BUCKET = "screenshots"

  class Error < StandardError; end

  module_function

  def enabled? = ENV["SUPABASE_URL"].present?

  def path_for(check) = "#{check.organization_id}/#{check.id}.jpg"

  # True once stored, false when storage is off. Raises Error when Supabase refuses it.
  def upload(path, jpeg)
    return false unless enabled?

    send_request(Net::HTTP::Post.new(uri("object/#{BUCKET}/#{path}"), "Content-Type" => "image/jpeg", "x-upsert" => "true"), jpeg)
    true
  end

  # Deletes the objects at these paths. Paths with no object are skipped.
  def delete(paths)
    return if paths.empty? || !enabled?

    send_request(Net::HTTP::Delete.new(uri("object/#{BUCKET}"), "Content-Type" => "application/json"), JSON.generate(prefixes: paths))
  end

  def uri(path) = URI("#{ENV.fetch("SUPABASE_URL").chomp("/")}/storage/v1/#{path}")

  def send_request(request, body)
    key = ENV.fetch("SUPABASE_SECRET_KEY")
    # Storage wants Authorization too. Supabase accepts an sb_secret_ key there only when it matches
    # apikey exactly; a legacy service_role key is a JWT and works either way.
    request["apikey"] = key
    request["Authorization"] = "Bearer #{key}"
    request.body = body
    uri = request.uri
    response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: 5, read_timeout: 20) do |http|
      http.request(request)
    end
    raise Error, "Storage answered HTTP #{response.code}: #{response.body.to_s.first(200)}" unless response.is_a?(Net::HTTPSuccess)

    response
  end
end
