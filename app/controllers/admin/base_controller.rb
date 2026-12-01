module Admin
  # Dashboard API. The dashboard signs in with Supabase Auth and sends the session's access token.
  # Each company has one admin: the Supabase user who created it.
  class BaseController < ApplicationController
    before_action :authenticate_admin!

    private

    attr_reader :current_user_id

    def authenticate_admin!
      @current_user_id = SupabaseAuth.user_id(bearer_token)
      render json: { error: "signed_out" }, status: :unauthorized unless current_user_id
    end

    def current_organization
      @current_organization ||= Organization.find_by(owner_id: current_user_id)
    end

    # The Settings page's data. notes explain entries left out of what was just saved.
    def render_settings(organization, status: :ok, notes: [])
      render status:, json: {
        organization: {
          id: organization.id,
          name: organization.name,
          api_key: organization.api_key,
          allowlist: organization.allowlist.to_s,
          protected_domains: organization.protected_domains.to_s,
          gemini_key_set: organization.gemini_api_key.present?,
        },
        notes:,
      }
    end

    def render_invalid(organization)
      render json: { error: "invalid", messages: organization.errors.full_messages }, status: :unprocessable_entity
    end
  end
end
