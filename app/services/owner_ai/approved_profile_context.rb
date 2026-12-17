module OwnerAi
  # Shared read boundary for the two existing paid owner AI contours.
  # Read current committed profile state rather than an association cached
  # when the controller/service was initialized. No client or draft content.
  # Callers still enforce their own actor, operation and paid-consent policy.
  class ApprovedProfileContext
    attr_reader :profile, :snapshot

    def initialize(workspace:)
      ProfessionalProfile.uncached do
        @profile = ProfessionalProfile.find_by(workspace_id: workspace.id)
        @snapshot = @profile.approved_snapshot if @profile&.onboarding_state == "approved" &&
          @profile.professional_capability_corrections.none?
      end
    end

    def public_facts
      return {} unless snapshot&.payload.is_a?(Hash)

      {
        "headline" => snapshot.payload["headline"],
        "public_summary" => snapshot.payload["public_summary_draft"].presence ||
          snapshot.payload["public_summary"]
      }.compact
    end
  end
end
