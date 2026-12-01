module Api
  module V1
    # Extension API. Authenticates with the organization key; identifies the device by header.
    class BaseController < ApplicationController
      before_action :authenticate_organization!

      private

      attr_reader :current_organization, :current_device

      def authenticate_organization!
        @current_organization = Organization.for_api_key(bearer_token)
        return render(json: { error: "bad_key" }, status: :unauthorized) unless current_organization

        @current_device = find_device
      end

      def find_device
        uid = request.headers["X-Device-Id"].to_s.first(64)
        return if uid.blank?

        device = current_organization.devices.find_or_create_by!(uid:)
        device.update_columns(last_seen_at: Time.current, label: device_label || device.label)
        device
      rescue ActiveRecord::RecordNotUnique
        current_organization.devices.find_by!(uid:)
      end

      # The extension sends the label percent-encoded, since headers only carry Latin-1.
      def device_label
        raw = request.headers["X-Device-Label"].to_s
        label = begin
          URI.decode_uri_component(raw)
        rescue ArgumentError
          raw
        end
        label.dup.force_encoding(Encoding::UTF_8).scrub("").gsub(/\p{Cc}/, " ").squish.first(100).presence
      end
    end
  end
end
