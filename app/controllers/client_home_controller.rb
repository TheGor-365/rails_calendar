# Identity-only client landing. No owner tables/legacy intakes accessible.
class ClientHomeController < ApplicationController
  before_action :require_verified_client!

  def show
    @pilot_enabled = ClientRequestPilot.enabled?(request: request)
    requests = @pilot_enabled ? current_user.client_project_intakes : ProjectIntake.none
    @client_request_count = requests.count
    @client_requests = requests.includes(:client_request_invitation).order(created_at: :desc, id: :desc).limit(25)
  end

  private

  def require_verified_client!
    return if client_signed_in?
    redirect_to sign_in_path, alert: "Client sign-in required"
  end
end
