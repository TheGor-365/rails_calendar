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
      payload = { role: "owner", badges: {
        owner_requests: badge(requests, I18n.t("intake.unread_count", count: requests)),
        owner_activity: badge(activity, I18n.t("notifications.unread"))
      } }
      if current_user.owner_workspace && %w[all unread].include?(params[:notifications])
        filter = params[:notifications]
        scope = filter == "unread" ? Activity::Inbox.unread_for(owner: current_user) :
          current_user.owner_workspace.activity_events
        events = scope.order(occurred_at: :desc, id: :desc).limit(100).to_a
        read_ids = ActivityEventRead.where(owner_user_id: current_user.id,
          activity_event_id: events.map(&:id)).pluck(:activity_event_id).to_set
        revision = Digest::SHA256.hexdigest([filter, I18n.locale, activity,
          events.map { |event| [event.id, read_ids.include?(event.id)] }].to_json)
        payload[:notifications] = { revision: revision }
        unless params[:notifications_revision] == revision
          payload[:notifications][:html] = render_to_string(partial: "owner_notifications/feed", formats: [:html],
            locals: { filter: filter, unread_count: activity, events: events, read_ids: read_ids })
        end
      end
      render json: payload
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
      if params[:requests] == "client"
        invitations = ClientRequestInvitation.addressed_to(current_user)
          .order(created_at: :desc, id: :desc).limit(50).to_a
        requests = current_user.client_project_intakes.includes(:client_request_invitation)
          .order(created_at: :desc, id: :desc).limit(50).to_a
        revision = Digest::SHA256.hexdigest([I18n.locale,
          invitations.map { |invite| [invite.id, invite.updated_at.iso8601(6), invite.state, invite.unread_for_recipient?] },
          requests.map { |item| [item.id, item.updated_at.iso8601(6), item.status,
            item.client_request_invitation&.submitted_at&.iso8601(6)] }].to_json)
        payload[:requests] = { revision: revision }
        unless params[:requests_revision] == revision
          payload[:requests][:html] = render_to_string(partial: "addressed_client_invitations/lists", formats: [:html],
            locals: { invitations: invitations, requests: requests })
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
