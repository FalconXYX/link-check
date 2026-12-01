module Admin
  class OrganizationsController < BaseController
    # Sign-up's second step. Sending it again (a retry, a second tab) returns the same company.
    def create
      return render_settings(current_organization) if current_organization

      organization = Organization.new(owner_id: current_user_id, name: params[:name].to_s)
      if organization.save
        render_settings(organization, status: :created)
      else
        render_invalid(organization)
      end
    rescue ActiveRecord::RecordNotUnique
      render_settings(Organization.find_by!(owner_id: current_user_id))
    end
  end
end
