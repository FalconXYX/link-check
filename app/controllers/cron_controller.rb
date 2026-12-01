# Vercel Cron calls this once a day with "Authorization: Bearer $CRON_SECRET". The cleanup and the
# phishing-list refresh each run even when the other fails.
class CronController < ApplicationController
  before_action :require_cron_secret

  def daily
    results = {}
    errors = []
    { purged: ScreenshotCleanup, feed_hosts: FeedRefresh }.each do |key, step|
      results[key] = step.run
    rescue StandardError => e
      Rails.logger.error("[Cron] #{step} failed: #{e.class}: #{e.message}")
      errors << "#{step}: #{e.message}"
    end
    Rails.logger.info("[Cron] #{results.to_json}")

    if errors.empty?
      render json: results
    else
      render json: { errors: }, status: :internal_server_error
    end
  end

  private

  def require_cron_secret
    secret = ENV["CRON_SECRET"].to_s
    return if secret.present? && ActiveSupport::SecurityUtils.secure_compare(bearer_token.to_s, secret)

    render json: { error: "unauthorized" }, status: :unauthorized
  end
end
