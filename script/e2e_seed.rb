# Creates (or resets) the company the end-to-end tests use, owned by a local Supabase user with a fresh
# password. Prints the company's key and the admin's sign-in. e2e/run.sh pipes it into the api container
# (the image leaves script/ out):
#   bin/rails runner - < script/e2e_seed.rb    (SUPABASE_URL, SUPABASE_SECRET_KEY and GEMINI_API_KEY from the environment)
require "net/http"

email = "e2e-admin@acme-corp.test"
password = SecureRandom.hex(16)

# Supabase's auth admin API. The local stack takes the key only as a Bearer token.
auth_admin = lambda do |method, path, body = nil|
  uri = URI("#{ENV.fetch("SUPABASE_URL")}/auth/v1/admin/#{path}")
  key = ENV.fetch("SUPABASE_SECRET_KEY")
  request = Net::HTTP.const_get(method).new(uri, "apikey" => key, "Authorization" => "Bearer #{key}", "Content-Type" => "application/json")
  request.body = JSON.generate(body) if body
  response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https") { |http| http.request(request) }
  raise "Supabase auth admin #{method.upcase} #{path}: HTTP #{response.code}" unless response.is_a?(Net::HTTPSuccess)

  JSON.parse(response.body)
end

user = auth_admin.call(:Get, "users?per_page=1000")["users"].find { |candidate| candidate["email"] == email }
user = if user
  auth_admin.call(:Put, "users/#{user["id"]}", { password: })
else
  auth_admin.call(:Post, "users", { email:, password:, email_confirm: true })
end

organization = Organization.find_or_initialize_by(owner_id: user.fetch("id"))
organization.update!(name: "Acme Corp", protected_domains: "acme-corp.test", allowlist: "",
                     gemini_api_key: ENV.fetch("GEMINI_API_KEY"))
puts "ORG_KEY=#{organization.api_key}", "ADMIN_EMAIL=#{email}", "ADMIN_PASSWORD=#{password}"
