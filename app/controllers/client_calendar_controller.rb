# Read-only timeline projected from recipient-owned records, never owner activity.
class ClientCalendarController < ApplicationController
  before_action :require_access!
  after_action :private_headers!

  def month
    @selected_date = selected_date
    return head :bad_request unless @selected_date
    @first = @selected_date.beginning_of_month
    @last = @selected_date.end_of_month
    @events = events_between(@first, @last).group_by { |event| event[:at].in_time_zone.to_date }
  end

  def day
    @selected_date = selected_date
    return head :bad_request unless @selected_date
    @events = events_between(@selected_date, @selected_date)
  end

  private

  def selected_date
    raw = params[:date]
    return Time.zone.today if raw.nil?
    return unless raw.is_a?(String) && raw.match?(/\A\d{4}-\d{2}-\d{2}\z/)
    date = Date.iso8601(raw)
    date if date.year.between?(2000, 2100)
  rescue ArgumentError
    nil
  end

  def events_between(first, last)
    range = first.in_time_zone...last.next_day.in_time_zone
    invitations = ClientRequestInvitation.addressed_to(current_user)
    events = {
      created_at: "received", recipient_read_at: "read", claimed_at: "claimed",
      submitted_at: "submitted", revoked_at: "revoked"
    }.flat_map do |column, kind|
      invitations.where(column => range).pluck(:id, :seed_title, column).map do |id, title, at|
        { kind: kind, title: title, at: at, path: addressed_client_invitation_path(id) }
      end
    end
    requests = current_user.client_project_intakes
    requests.where(created_at: range).where.missing(:client_request_invitation)
      .pluck(:id, :title, :created_at).each do |id, title, at|
        events << { kind: "request_created", title: title, at: at, path: client_request_path(id) }
      end
    events.sort_by { |event| [event[:at], event[:kind], event[:path]] }
  end

  def require_access!
    return head :not_found unless ClientRequestPilot.enabled?(request: request)
    redirect_to sign_in_path unless client_signed_in?
  end

  def private_headers!
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Robots-Tag"] = "noindex, nofollow"
  end
end
