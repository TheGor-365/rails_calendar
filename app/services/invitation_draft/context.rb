require "json"
require "digest"

module InvitationDraft
  # Only server-scoped, approved context. No raw client history, interview
  # notes, attachments, private summaries or another workspace's records.
  class Context
    class Unavailable < StandardError; end
    MAX_BYTES = 12_000
    attr_reader :profile, :snapshot, :digest

    def initialize(owner:, workspace:, allow_private_classifications: false, history: [])
      unless owner&.role == "owner" && workspace&.persisted? &&
             workspace.owner_user_id == owner.id
        raise Unavailable, "Owner workspace required"
      end
      @profile = ProfessionalProfile.find_by(workspace_id: workspace.id)
      @snapshot = @profile&.approved_snapshot
      unless @snapshot && @profile.onboarding_state == "approved" &&
             @profile.professional_capability_corrections.none?
        raise Unavailable, "Approved current profile required"
      end
      source = @snapshot.payload
      raise Unavailable, "Invalid profile source" unless source.is_a?(Hash)
      capabilities = @profile.professional_capabilities.where(snapshot_version: @snapshot.version).order(:domain, :id)
      unless allow_private_classifications == true
        capabilities = capabilities.where(privacy_scope: %w[client_shareable public_approved])
      end
      domains = OwnerIntelligence::Catalog.options_for("B").keys |
                OwnerIntelligence::Catalog.options_for("C").keys
      rows = capabilities.filter_map do |row|
        next unless domains.include?(row.domain) && row.domain != "other"
        { "id" => "CAP-#{row.id}", "domain" => row.domain,
          "delivery_mode" => row.delivery_mode, "experience_claim" => row.experience_claim,
          "evidence_status" => row.evidence_status, "willingness" => row.willingness,
          "review_required" => true }
      end
      raise Unavailable, "No authorized capability context" if rows.empty?
      policy = @profile.work_policies.find_by(snapshot_version: @snapshot.version)
      raise Unavailable, "Approved work policy required" unless policy
      no_go = Array(policy.hard_no_go)
      unless (no_go - OwnerIntelligence::Catalog.options_for("D").keys).empty? && !no_go.include?("other")
        raise Unavailable, "Review custom work exclusions first"
      end
      data = {
        "profile_version" => @snapshot.version, "profile_digest" => @snapshot.digest,
        "profile" => { "headline" => source["headline"],
          "public_summary" => source["public_summary_draft"].presence || source["public_summary"] }.compact,
        "capabilities" => rows, "hard_exclusions" => no_go.sort,
        "published_services" => OwnerAi::CatalogueContext.new(workspace: workspace).entries,
        "prior_work" => history_rows!(history),
        "source_status" => "Owner-approved classifications; prior work summaries are owner-supplied, not independent verification."
      }
      @json = JSON.generate(data).freeze
      raise Unavailable, "Context too large" if @json.bytesize > MAX_BYTES
      @digest = Digest::SHA256.hexdigest(@json).freeze
    end

    def payload
      JSON.parse(@json)
    end

    def evidence_ids
      data = payload
      (data.fetch("capabilities") + data.fetch("prior_work")).map { |row| row.fetch("id") }
    end

    private

    # Explicitly supplied share-safe summaries; not an automatic portfolio import.
    def history_rows!(history)
      unless history.is_a?(Array) && history.size <= 3
        raise Unavailable, "Invalid prior work summaries"
      end
      history.each_with_index.map do |row, index|
        unless row.is_a?(Hash) && row.keys.sort == %w[approved summary] &&
               row["approved"] == true && Protocol.text?(row["summary"], 600)
          raise Unavailable, "Prior work summary requires explicit approval"
        end
        { "id" => "HIST-#{index + 1}", "summary" => row.fetch("summary"),
          "evidence_status" => "self_reported" }
      end
    end
  end
end
