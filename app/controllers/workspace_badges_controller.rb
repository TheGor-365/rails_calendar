# Private, read-only projection for the current authenticated participant.
class WorkspaceBadgesController < ApplicationController
  def show
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Robots-Tag"] = "noindex, nofollow"
    return head :not_found unless ClientRequestPilot.enabled?(request: request)

    return head :not_found unless current_user &&
      params[:participant].is_a?(String) && params[:participant] == current_user.id.to_s

    if owner_signed_in?
      requests = OwnerIntakeInbox.unread_for(owner: current_user).count
      activity = current_user.owner_workspace ? Activity::Inbox.unread_for(owner: current_user).count : 0
      render json: { role: "owner", badges: {
        owner_requests: badge(requests, I18n.t("intake.unread_count", count: requests)),
        owner_activity: badge(activity, I18n.t("notifications.unread"))
      } }
    elsif client_signed_in?
      count = ClientRequestInvitation.unread_addressed_to(current_user).count
      render json: { role: "client", badges: { client_invites: badge(count, I18n.t("notifications.unread")) } }
    else
      head :not_found
    end
  end

  private

  def badge(count, label)
    { count: count, label: label, text: count > 99 ? "99+" : count.to_s }
  end
end
