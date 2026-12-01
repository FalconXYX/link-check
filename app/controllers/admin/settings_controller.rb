module Admin
  class SettingsController < BaseController
    before_action :require_organization

    def show
      render_settings(current_organization)
    end

    # A blank Gemini key keeps the saved one, so the form never has to show it.
    def update
      organization = current_organization
      attrs = params.permit(:name, :allowlist, :protected_domains, :gemini_api_key)
      gemini_key = attrs.delete(:gemini_api_key).to_s.strip.presence
      organization.assign_attributes(attrs)
      organization.gemini_api_key = gemini_key if gemini_key

      if organization.save
        render_settings(organization, notes: [Organization.invalid_domains_note("#{attrs[:allowlist]}\n#{attrs[:protected_domains]}")].compact)
      else
        render_invalid(organization)
      end
    end

    private

    # Signed in, but sign-up stopped before the company was named.
    def require_organization
      render json: { error: "no_organization" }, status: :not_found unless current_organization
    end
  end
end
