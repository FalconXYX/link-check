module Api
  module V1
    class ChecksController < BaseController
      def create
        url = params[:url]
        return render(json: { error: "invalid_url" }, status: :unprocessable_entity) unless url.is_a?(String) && url.present?

        check = LinkCheck.run(
          organization: current_organization,
          device: current_device,
          url:,
          trigger: params[:trigger].presence_in(Check::TRIGGERS) || "navigation",
        )
        render json: check.api_payload
      rescue URI::Error
        render json: { error: "invalid_url" }, status: :unprocessable_entity
      end

      # "Open anyway" on a suspicious verdict. Only the device the check was made for can record it.
      def override
        check = current_device&.checks&.find_by(id: params[:id], verdict: "suspicious")
        return render(json: { error: "not_found" }, status: :not_found) unless check

        check.update!(overridden_at: Time.current) unless check.overridden_at
        render json: { ok: true }
      end
    end
  end
end
