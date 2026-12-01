class Check < ApplicationRecord
  VERDICTS = %w[safe suspicious dangerous].freeze
  TRIGGERS = %w[navigation link].freeze

  belongs_to :organization
  belongs_to :device, optional: true

  validates :verdict, inclusion: { in: VERDICTS }
  validates :trigger, inclusion: { in: TRIGGERS }
  validates :url, :host, presence: true

  def reason_list = Array(reasons).map { |reason| reason.with_indifferent_access }

  def employee_reasons = reason_list.select { |reason| %w[danger warning info].include?(reason[:level]) }

  def api_payload
    { id:, verdict:, domain:, host:, score:, trust: trust?,
      reasons: employee_reasons.map { |r| r.slice(:text, :probability, :level) } }
  end

  # Whether the browser may skip checks on this site for Organization::TRUST_DAYS: only after a
  # full check (sandbox visit and Gemini answers) of a page on the link's own site.
  def trust?
    verdict == "safe" && answers.present? && sandbox_error.blank? && link_site?(final_url)
  end

  private

  # A redirect to another site means the sandbox judged that site, not the link's.
  def link_site?(final_url)
    return true if final_url.blank?
    return false unless final_url.match?(%r{\Ahttps?://[^/?#]}i)

    UrlSignals.new(final_url).domain == domain
  rescue URI::Error
    false
  end
end
