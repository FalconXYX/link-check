source "https://rubygems.org"

gem "rails", "~> 8.1.4", ">= 8.1.4.1"
# Supabase Postgres
gem "pg", "~> 1.7"
gem "puma", ">= 5.0"
# The dashboard on GitHub Pages calls the admin endpoints from the browser.
gem "rack-cors", "~> 3.0"

# Windows does not include zoneinfo files, so bundle the tzinfo-data gem
gem "tzinfo-data", platforms: %i[ windows jruby ]

# Reduces boot times through caching; required in config/boot.rb
gem "bootsnap", require: false

gem "public_suffix", "~> 7.0"
gem "simpleidn", "~> 0.3.0"

group :development do
  # Reads the Tranco list for bin/rails extension:top_sites and eval:run.
  gem "rubyzip", "~> 3.7", require: false
end

group :development, :test do
  # See https://guides.rubyonrails.org/debugging_rails_applications.html#debugging-with-the-debug-gem
  gem "debug", platforms: %i[ mri windows ], require: "debug/prelude"

  # Audits gems for known security defects (use config/bundler-audit.yml to ignore issues)
  gem "bundler-audit", require: false

  # Static analysis for security vulnerabilities [https://brakemanscanner.org/]
  gem "brakeman", require: false

  # Omakase Ruby styling [https://github.com/rails/rubocop-rails-omakase/]
  gem "rubocop-rails-omakase", require: false
end

group :test do
  gem "webmock", "~> 3.41"
end
