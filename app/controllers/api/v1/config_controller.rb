module Api
  module V1
    class ConfigController < BaseController
      def show
        render json: current_organization.config_payload
      end
    end
  end
end
