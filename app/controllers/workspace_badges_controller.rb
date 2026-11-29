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
      payload = { role: "client", badges: { client_invites: badge(count, I18n.t("notifications.unread")) } }
      if %w[all unread].include?(params[:notifications])
        filter = params[:notifications]
        scope = filter == "all" ? ClientRequestInvitation.addressed_to(current_user) :
          ClientRequestInvitation.unread_addressed_to(current_user)
        invitations = scope.order(created_at: :desc, id: :desc).limit(100).to_a
        # Exclude CSRF tokens from the digest: randomized masked tokens vary each render.
        revision = Digest::SHA256.hexdigest([filter, I18n.locale, count,
          invitations.map { |invite| [invite.id, invite.updated_at.iso8601(6), invite.state] }].to_json)
        payload[:notifications] = { revision: revision }
        unless params[:notifications_revision] == revision
          payload[:notifications][:html] = render_to_string(partial: "client_notifications/feed", formats: [:html],
            locals: { filter: filter, unread_count: count, invitations: invitations })
        end
      end
      render json: payload
    else
      head :not_found
    end
  end

  private

  def badge(count, label)
    { count: count, label: label, text: count > 99 ? "99+" : count.to_s }
  end
end
