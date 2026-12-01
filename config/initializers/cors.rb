# The dashboard (GitHub Pages) calls the admin endpoints from the browser. DASHBOARD_ORIGINS lists
# its origins, comma-separated: https://falconxyx.github.io,http://127.0.0.1:8765
Rails.application.config.middleware.insert_before 0, Rack::Cors do
  allow do
    origins(*ENV.fetch("DASHBOARD_ORIGINS", "").split(",").map(&:strip).reject(&:empty?))
    resource "/admin/*", headers: %w[Authorization Content-Type], methods: %i[get post patch options]
  end
end
