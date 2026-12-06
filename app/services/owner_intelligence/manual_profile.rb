require "digest"
require "json"
require "openssl"

module OwnerIntelligence
  # R1B private manual command boundary. No provider, publication, catalogue
  # generation, or caller-selected profile/workspace IDs.
  class ManualProfile
    class Invalid < StandardError; end
    class Stale < Invalid; end

    def initialize(owner:)
      @owner = owner
      authorize!
    end

    # Explicit start only; reading the cabinet never creates a profile.
    def start!
      @owner.with_lock do
        authorize!
        workspace = Workspace.find_or_create_by!(owner_user_id: @owner.id)
        workspace.professional_profile || workspace.create_professional_profile!
      end
    end

    def profile
      authorize!
      ProfessionalProfile.joins(:workspace).find_by(workspaces: { owner_user_id: @owner.id })
    end

    def save_answer!(section_key:, selected_options:, notes:, unsure:, base_revision:)
      unless Catalog::KEYS.include?(section_key) && selected_options.is_a?(Array) &&
             selected_options.uniq == selected_options &&
             selected_options.all? { |value| Catalog.options_for(section_key).key?(value) } &&
             notes.is_a?(String) && notes.length <= 800 && [true, false].include?(unsure) &&
             base_revision.is_a?(Integer) && base_revision >= 0
        raise Invalid, "Invalid manual answer"
      end
      notes = notes.strip
      if (unsure && selected_options.any?) ||
         (selected_options.empty? && notes.empty? && !unsure) ||
         (selected_options.include?("other") && notes.empty?)
        raise Invalid, "Choose an answer or explicitly record uncertainty"
      end

      scoped = profile || raise(ActiveRecord::RecordNotFound)
      scoped.with_lock do
        authorize!
        answer = scoped.owner_interview_answers.find_or_initialize_by(section_key: section_key)
        values = Catalog.options_for(section_key).keys & selected_options
        if answer.persisted?
          assert_answer_lineage!(answer)
          unchanged = answer.selected_options == values && answer.notes.to_s == notes && answer.unsure == unsure
          next answer if unchanged && [answer.revision, answer.revision - 1].include?(base_revision)
          raise Stale, "Answer changed" unless answer.revision == base_revision
        else
          raise Stale, "Answer changed" unless base_revision.zero?
        end
        revision = answer.persisted? ? answer.revision + 1 : 1
        answer.assign_attributes(selected_options: values, notes: notes, unsure: unsure, revision: revision)
        answer.save!
        answer.owner_interview_answer_revisions.create!(revision: revision, snapshot: answer.snapshot)
        scoped.update!(onboarding_state: "draft") unless scoped.onboarding_state == "draft"
        answer
      end
    end

    # Preview binds the exact private proposal to the account, answer revisions
    # and prior approved version. GET callers have no mutation side effect.
    def preview(headline:, private_summary:, public_summary:)
      scoped = profile || raise(ActiveRecord::RecordNotFound)
      scoped.with_lock do
        authorize!
        payload = build_payload(scoped, headline, private_summary, public_summary)
        { payload: payload, review_token: token(scoped, payload, scoped.approved_snapshot&.version.to_i) }
      end
    end

    def approve!(headline:, private_summary:, public_summary:, review_token:, confirmed:)
      raise Invalid, "Explicit approval required" unless confirmed == true && review_token.is_a?(String)
      scoped = profile || raise(ActiveRecord::RecordNotFound)
      scoped.with_lock do
        authorize!
        payload = build_payload(scoped, headline, private_summary, public_summary)
        previous = scoped.approved_snapshot
        version = previous&.version.to_i
        if previous && scoped.onboarding_state == "approved" && previous.payload == payload &&
           ActiveSupport::SecurityUtils.secure_compare(review_token, token(scoped, payload, version - 1))
          next previous
        end
        raise Stale, "Review changed" unless ActiveSupport::SecurityUtils.secure_compare(review_token, token(scoped, payload, version))
        # A repeat of an identical approved proposal does not create history.
        next previous if previous && scoped.onboarding_state == "approved" && previous.payload == payload

        version += 1
        snapshot = scoped.professional_context_snapshots.create!(version: version,
          payload: payload, digest: Digest::SHA256.hexdigest(JSON.generate(payload)), approved_at: Time.current)
        payload.fetch("capabilities").each do |capability|
          scoped.professional_capabilities.create!(capability.merge("snapshot_version" => version))
        end
        scoped.work_policies.create!(snapshot_version: version,
          hard_no_go: payload.fetch("hard_no_go"), work_preferences: payload.fetch("work_preferences"),
          notes: scoped.owner_interview_answers.find_by!(section_key: "D").notes.to_s)
        scoped.update!(headline: payload.fetch("headline"), private_summary: payload.fetch("private_summary"),
          public_summary: payload.fetch("public_summary_draft"), onboarding_state: "approved")
        snapshot
      end
    end

    private

    def authorize!
      raise ActiveRecord::RecordNotFound unless @owner&.persisted? && @owner.reload.role == "owner"
    end

    def assert_answer_lineage!(answer)
      revision = answer.owner_interview_answer_revisions.find_by(revision: answer.revision)
      raise Stale, "Answer history mismatch" unless revision && revision.snapshot == answer.snapshot
    end

    def build_payload(scoped, headline, private_summary, public_summary)
      unless [headline, private_summary, public_summary].all? { |value| value.is_a?(String) }
        raise Invalid, "Invalid profile text"
      end
      headline, private_summary, public_summary = [headline, private_summary, public_summary].map(&:strip)
      unless headline.length.between?(5, 160) && private_summary.length.between?(10, 1500) &&
             public_summary.length <= 1000 && scoped.interview_complete?
        raise Invalid, "Incomplete profile"
      end
      scoped.owner_interview_answers.each { |answer| assert_answer_lineage!(answer) }
      Compiler.build(profile: scoped, headline: headline, private_summary: private_summary, public_summary: public_summary)
    end

    def token(scoped, payload, version)
      key = Rails.application.key_generator.generate_key("r1b/manual-profile-review/v1", 32)
      OpenSSL::HMAC.hexdigest("SHA256", key, JSON.generate(["manual_profile_v1", @owner.id, scoped.id,
        version, scoped.current_answer_digest, payload]))
    end
  end
end
