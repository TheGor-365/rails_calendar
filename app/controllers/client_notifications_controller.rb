# Recipient-scoped notification feed; invitation read state is shared with Requests.
class ClientNotificationsController < ApplicationController
  before_action :require_access!

  def index
    @filter = params[:filter] == "all" ? "all" : "unread"
    @unread_count = ClientRequestInvitation.unread_addressed_to(current_user).count
    scope = @filter == "all" ? ClientRequestInvitation.addressed_to(current_user) :
      ClientRequestInvitation.unread_addressed_to(current_user)
    @invitations = scope.order(created_at: :desc, id: :desc).limit(100)
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Robots-Tag"] = "noindex, nofollow"
  end

  private

  def require_access!
    return head :not_found unless ClientRequestPilot.enabled?(request: request)
    redirect_to sign_in_path unless client_signed_in?
  end
end
