require "test_helper"
require_relative "../../support/owner_service_catalogue_test_data"

class AdaptiveOpportunityGenerationTest < ActiveSupport::TestCase
  include OwnerServiceCatalogueTestData
  Generation = OwnerIntelligence::AdaptiveOpportunityGeneration
  Discovery = OwnerIntelligence::ProfessionalDiscovery

  setup do
    @owner = make_test_owner("adaptive-opportunity@example.test")
    @profile = @owner.create_owner_workspace!.create_professional_profile!
    @discovery = Discovery.new(owner: @owner, profile: @profile)
    @digest = @discovery.read.fetch("source_digest")
    @discovery.append_round!(source_digest: @digest, base_revision: 0, locale: "en", proposal: { "questions" => [
      { "text" => "What work do you perform?", "multiple" => false, "options" => ["Photography", "Tailoring"], "source_ids" => [] },
      { "text" => "What communication channel?", "multiple" => false, "options" => ["Email", "Phone"], "source_ids" => [] }
    ] })
    row = @discovery.save_answer!(source_digest: @digest, base_revision: 1, question_id: "Q-1", selected: ["O-1"], note: "")
    row = @discovery.save_answer!(source_digest: @digest, base_revision: row.version, question_id: "Q-2", selected: ["O-1"], note: "")
    row = @discovery.start_adaptive!(source_digest: @digest, base_revision: row.version, locale: "en", confirmation: true)
    row = @discovery.register_adaptive_entities!(source_digest: @digest, base_revision: row.version,
      declarations: [{ "kind" => "skill", "label" => "Portrait lighting", "source_ids" => ["Q-1"] }], confirmation: true)
    @skill = row.payload.fetch("entities").sole.fetch("id")
    @prefix = "hard_skills:skill:#{@skill}:"
    candidates = { "level" => "independent", "autonomy" => "independent", "willingness" => "actively_offer" }.map do |field, value|
      { "criterion_id" => @prefix + field, "proposed_state" => "confirmed", "value" => value, "reason" => nil, "source_ids" => ["Q-1"] }
    end
    draft = @discovery.preview_evidence!(source_digest: @digest, base_revision: row.version, candidates: candidates).fetch("draft")
    @row = @discovery.save_adaptive_review!(source_digest: @digest, base_revision: row.version, candidates: candidates,
      expected_digest: draft.fetch("digest"), decisions: draft.fetch("candidates").to_h { |candidate| [candidate.fetch("id"), "accept"] }, confirmation: true)
    @service = Generation.new(owner: @owner, profile: @profile)
    @old_key = ENV["XAI_API_KEY"]
    ENV["XAI_API_KEY"] = "xai-synthetic-test-only-no-network-key"
  end

  teardown do
    ENV["XAI_API_KEY"] = @old_key
  end

  def args
    { source_digest: @digest, base_revision: @row.version, skill_ids: [@skill] }
  end

  def proposal
    { "services" => [{ "label" => "Studio portraits", "skill_ids" => [@skill],
      "criterion_ids" => %w[level autonomy willingness].map { |field| @prefix + field },
      "client_problem" => "Needs a portrait", "outcome" => "Proposed portraits", "scope" => "One subject",
      "acceptance" => "Agree selection", "prerequisites" => ["Studio access"], "exclusions" => [],
      "inputs" => ["Brief"], "deliverables" => ["Portrait images"] }] }
  end

  def mock_provider(result, requests, before_response: nil, response_id: "response-opportunity-fictional")
    response = Struct.new(:code, :body).new("200", JSON.generate(
      status: "completed", id: response_id,
      output: [{ type: "message", content: [{ type: "output_text", text: JSON.generate(result) }] }],
      usage: { cost_in_usd_ticks: 100_000, input_tokens: 100, output_tokens: 50 }))
    http = Object.new
    http.define_singleton_method(:request) do |req|
      requests << JSON.parse(req.body)
      before_response&.call
      response
    end
    Generation.stub(:enabled?, true) do
      Net::HTTP.stub(:start, ->(*_args, **_kwargs, &block) { block.call(http) }) { yield }
    end
  end

  test "one exact charge and free replay recovery without domain mutation" do
    requests = []
    preview = nil
    assert_no_difference ["ProfessionalDiscoveryRevision.count", "ServiceOffering.count", "ProfessionalContextSnapshot.count"] do
      mock_provider(proposal, requests) do
        assert_equal "available", @service.attempt_state(**args)
        assert_raises(Generation::Unavailable) { @service.generate!(**args, paid_consent: "true") }
        assert_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"], 1 do
          preview = @service.generate!(**args, paid_consent: true)
          assert_equal preview, @service.generate!(**args, paid_consent: true)
        end
      end
      Generation.stub(:enabled?, false) do
        Net::HTTP.stub(:start, ->(*) { flunk "Recovery must not call provider" }) do
          assert_equal "recoverable", @service.attempt_state(**args)
          assert_equal preview, @service.recover!(**args)
        end
      end
    end
    assert_equal 1, requests.size
    assert_equal false, requests.first.fetch("store")
    assert_equal [], requests.first.fetch("tools")
    assert_equal Generation::VERSION, requests.first.dig("text", "format", "name")
    assert_equal "proposed", preview.fetch("services").sole.fetch("state")
    refute preview.fetch("publication_allowed")
    entry = @profile.ai_spend_entries.sole
    assert_equal "settled", entry.status
    assert_equal 100_000, entry.charged_ticks
    refute entry.result.key?("input")
  end

  test "unrelated revision recovers identical relevant input with new binding without recharging" do
    requests = []
    original = nil
    mock_provider(proposal, requests) { original = @service.generate!(**args, paid_consent: true) }
    entry = @profile.ai_spend_entries.sole
    stored = entry.result.deep_dup
    row = @discovery.save_adaptive_answer!(source_digest: @digest, base_revision: @row.version,
      question_id: "Q-2", selected: ["O-2"], note: "")
    current = args.merge(base_revision: row.version)
    mock_provider(proposal, requests) do
      assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"] do
        recovered = @service.recover!(**current)
        refute_equal original.fetch("digest"), recovered.fetch("digest")
        assert_equal entry.request_digest, recovered.dig("recovered_from", "request_digest")
        assert_equal recovered, @service.generate!(**current, paid_consent: true)
        assert_raises(Discovery::Conflict) { @service.recover!(**args) }
      end
    end
    assert_equal 1, requests.size
    assert_equal stored, entry.reload.result
  end

  test "invalid completed result is accounted without storing or retrying invalid proposal" do
    requests = []
    invalid = { "services" => [proposal.fetch("services").sole.merge("skill_ids" => ["foreign"])] }
    mock_provider(invalid, requests) do
      assert_difference "AiSpendEntry.count", 1 do
        assert_raises(Generation::Unavailable) { @service.generate!(**args, paid_consent: true) }
      end
      assert_equal "invalid_result", @service.attempt_state(**args)
      assert_raises(Generation::Unavailable) { @service.generate!(**args, paid_consent: true) }
      assert_raises(Generation::Unavailable) { @service.recover!(**args) }
    end
    entry = @profile.ai_spend_entries.sole
    assert_equal "settled", entry.status
    assert_equal 100_000, entry.charged_ticks
    refute entry.result.key?("proposal")
    assert_equal 1, requests.size
  end

  test "timeout blocks fresh requests and both other adaptive operations" do
    Generation.stub(:enabled?, true) do
      Net::HTTP.stub(:start, ->(*) { raise Timeout::Error }) do
        assert_raises(Generation::Unavailable) { @service.generate!(**args, paid_consent: true) }
      end
      assert_equal "uncertain", @service.attempt_state(**args)
      Net::HTTP.stub(:start, ->(*) { flunk "Uncertain charge must not retry" }) do
        assert_raises(Generation::Unavailable) { @service.generate!(**args, paid_consent: true) }
      end
    end
    assert_equal "uncertain", @profile.ai_spend_entries.sole.status
    discovery = OwnerIntelligence::AdaptiveDiscoveryGeneration.new(owner: @owner, profile: @profile)
    extraction = OwnerIntelligence::AdaptiveEvidenceExtraction.new(owner: @owner, profile: @profile)
    assert discovery.send(:unresolved?)
    assert extraction.send(:unresolved?)
  end

  test "empty settled result is no change and disabled provider or foreign owner cannot charge" do
    requests = []
    assert_no_difference "AiSpendEntry.count" do
      Generation.stub(:enabled?, false) do
        assert_equal "provider_off", @service.attempt_state(**args)
        assert_raises(Generation::Unavailable) { @service.generate!(**args, paid_consent: true) }
      end
      assert_raises(ActiveRecord::RecordNotFound) do
        Generation.new(owner: make_test_owner("foreign-opportunity-generation@example.test"), profile: @profile)
      end
    end
    mock_provider({ "services" => [] }, requests) do
      result = @service.generate!(**args, paid_consent: true)
      assert_equal "no_change", result.fetch("state")
      assert_equal result, @service.recover!(**args)
      assert_equal result, @service.generate!(**args, paid_consent: true)
    end
    assert_equal 1, requests.size
  end

  test "revision change during network settles original charge and cannot attach stale preview" do
    requests = []
    row = nil
    mock_provider(proposal, requests, before_response: -> {
      row = @discovery.save_adaptive_answer!(source_digest: @digest, base_revision: @row.version,
        question_id: "Q-2", selected: ["O-2"], note: "")
    }) do
      assert_raises(Discovery::Conflict) { @service.generate!(**args, paid_consent: true) }
    end
    entry = @profile.ai_spend_entries.sole
    assert_equal "settled", entry.status
    assert_equal 100_000, entry.charged_ticks
    assert_equal 1, requests.size
    assert_equal entry.request_digest, @service.recover!(**args.merge(base_revision: row.version)).dig("recovered_from", "request_digest")
  end

  test "explicit paid service review appends one immutable private revision without spending or canonical writes" do
    requests = []
    preview = nil
    mock_provider(proposal, requests) { preview = @service.generate!(**args, paid_consent: true) }
    entry = @profile.ai_spend_entries.sole
    id = preview.fetch("services").sole.fetch("id")
    command = { source_digest: @digest, base_revision: @row.version, kind: "services",
      selection: { "skill_ids" => [@skill] }, expected_digest: preview.fetch("digest"),
      decisions: { id => "accept" }, confirmation: true }
    prior = @row.payload.deep_dup
    Generation.stub(:enabled?, false) do
      Net::HTTP.stub(:start, ->(*) { flunk "Review must not call provider" }) do
        assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ServiceOffering.count", "ProfessionalContextSnapshot.count"] do
          assert_raises(Discovery::Invalid) { @discovery.apply_adaptive_commercial_review!(**command.merge(confirmation: false)) }
          assert_raises(Discovery::Invalid) { @discovery.apply_adaptive_commercial_review!(**command.merge(decisions: {})) }
          assert_raises(Discovery::Conflict) { @discovery.apply_adaptive_commercial_review!(**command.merge(expected_digest: "f" * 64)) }
          reviewed = nil
          assert_difference ["ProfessionalDiscoveryRevision.count", "DomainOutboxEvent.count", "ActivityEvent.count"], 1 do
            reviewed = @discovery.apply_adaptive_commercial_review!(**command)
            assert_equal reviewed.id, @discovery.apply_adaptive_commercial_review!(**command).id
          end
          assert_equal prior.fetch("entities"), reviewed.payload.fetch("entities")
          assert_equal prior.fetch("reviews"), reviewed.payload.fetch("reviews")
          assert_equal prior, @row.reload.payload
          assert_equal "retained", reviewed.payload.dig("commercial_reviews", entry.request_digest, "decisions", id, "outcome")
          assert_equal preview.fetch("services").sole, reviewed.payload.dig("commercial_candidates", id, "candidate")
          next_preview = @service.recover!(**args.merge(base_revision: reviewed.version))
          assert_raises(Discovery::Invalid) do
            @discovery.apply_adaptive_commercial_review!(**command.merge(base_revision: reviewed.version, expected_digest: next_preview.fetch("digest")))
          end
        end
      end
    end
    assert_equal 1, requests.size
  end

  test "commercial handoff revalidates retained hypothesis without spending and hides changed content" do
    requests = []
    preview = nil
    mock_provider(proposal, requests) { preview = @service.generate!(**args, paid_consent: true) }
    candidate = preview.fetch("services").sole
    id = candidate.fetch("id")
    reviewed = @discovery.apply_adaptive_commercial_review!(source_digest: @digest, base_revision: @row.version,
      kind: "services", selection: { "skill_ids" => [@skill] }, expected_digest: preview.fetch("digest"),
      decisions: { id => "accept" }, confirmation: true)
    selection = { source_digest: @digest, base_revision: reviewed.version, candidate_ids: [id] }
    Generation.stub(:enabled?, false) do
      Net::HTTP.stub(:start, ->(*) { flunk "Handoff must not call provider" }) do
        assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)",
          "ServiceOffering.count", "ProfessionalContextSnapshot.count", "DomainOutboxEvent.count", "ActivityEvent.count"] do
          handoff = @discovery.adaptive_commercial_handoff!(**selection)
          assert_equal handoff, @discovery.adaptive_commercial_handoff!(**selection)
          assert_equal 1, handoff.fetch("current_count")
          assert_equal 1, handoff.fetch("total_candidate_count")
          assert_equal candidate, handoff.fetch("candidates").sole.fetch("candidate")
          refute handoff.fetch("compiler_ready")
          refute handoff.fetch("publication_allowed")
          refute handoff.fetch("candidates").sole.fetch("canonical_fact")
          assert_raises(Discovery::Invalid) { @discovery.adaptive_commercial_handoff!(**selection.merge(candidate_ids: ["foreign"])) }
          assert_raises(Discovery::Invalid) { @discovery.adaptive_commercial_handoff!(**selection.merge(candidate_ids: [id, id])) }
          assert_raises(Discovery::Conflict) { @discovery.adaptive_commercial_handoff!(**selection.merge(base_revision: @row.version)) }
        end
        unrelated = @discovery.save_adaptive_answer!(source_digest: @digest, base_revision: reviewed.version,
          question_id: "Q-2", selected: ["O-2"], note: "")
        current = @discovery.adaptive_commercial_handoff!(**selection.merge(base_revision: unrelated.version))
        assert_equal 1, current.fetch("current_count")
        changed = @discovery.save_adaptive_answer!(source_digest: @digest, base_revision: unrelated.version,
          question_id: "Q-1", selected: ["O-2"], note: "")
        blocked = @discovery.adaptive_commercial_handoff!(**selection.merge(base_revision: changed.version))
        assert_equal 0, blocked.fetch("current_count")
        assert_equal "revalidation_required", blocked.fetch("candidates").sole.fetch("state")
        refute blocked.fetch("candidates").sole.key?("candidate")
        assert_equal candidate, changed.payload.dig("commercial_candidates", id, "candidate")
      end
    end
    assert_equal 1, requests.size
  end

  test "revocation is explicit immutable replay safe and prevents handoff without provider access" do
    requests = []
    preview = nil
    mock_provider(proposal, requests) { preview = @service.generate!(**args, paid_consent: true) }
    id = preview.fetch("services").sole.fetch("id")
    reviewed = @discovery.apply_adaptive_commercial_review!(
      **args.except(:skill_ids), kind: "services", selection: { "skill_ids" => [@skill] },
      expected_digest: preview.fetch("digest"), decisions: { id => "accept" }, confirmation: true)
    retained = reviewed.payload.fetch("commercial_candidates").fetch(id)
    command = { source_digest: @digest, base_revision: reviewed.version, candidate_id: id,
      expected_candidate_digest: retained.fetch("candidate_digest"), confirmation: true }
    Generation.stub(:enabled?, false) do
      Net::HTTP.stub(:start, ->(*) { flunk "Revocation must not call provider" }) do
        assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ServiceOffering.count", "ProfessionalContextSnapshot.count"] do
          assert_raises(Discovery::Invalid) { @discovery.revoke_adaptive_commercial_candidate!(**command.merge(confirmation: false)) }
          assert_raises(Discovery::Invalid) { @discovery.revoke_adaptive_commercial_candidate!(**command.merge(expected_candidate_digest: "f" * 64)) }
          assert_difference ["ProfessionalDiscoveryRevision.count", "DomainOutboxEvent.count", "ActivityEvent.count"], 1 do
            revoked = @discovery.revoke_adaptive_commercial_candidate!(**command)
            assert_equal revoked.id, @discovery.revoke_adaptive_commercial_candidate!(**command).id
            assert_empty revoked.payload.fetch("commercial_candidates")
            assert_equal reviewed.payload.fetch("commercial_reviews"), revoked.payload.fetch("commercial_reviews")
            assert_equal retained, reviewed.reload.payload.fetch("commercial_candidates").fetch(id)
            assert_raises(Discovery::Invalid) do
              @discovery.adaptive_commercial_handoff!(source_digest: @digest, base_revision: revoked.version, candidate_ids: [id])
            end
          end
        end
      end
    end
    assert_equal 1, requests.size
  end

  test "explicit replacement recovers the accepted new settled scope without another charge and preserves history" do
    requests = []
    initial = nil
    mock_provider(proposal, requests) { initial = @service.generate!(**args, paid_consent: true) }
    original_entry = @profile.ai_spend_entries.sole
    original = initial.fetch("services").sole
    id = original.fetch("id")
    review_args = { source_digest: @digest, kind: "services", selection: { "skill_ids" => [@skill] },
      decisions: { id => "accept" }, confirmation: true }
    first = @discovery.apply_adaptive_commercial_review!(**review_args,
      base_revision: @row.version, expected_digest: initial.fetch("digest"))
    first_payload = first.payload.deep_dup
    original_retained = first_payload.fetch("commercial_candidates").fetch(id)

    # A newly reviewed relevant criterion changes the request fingerprint;
    # an unrelated revision must not be used to obtain a second paid result.
    criterion = @prefix + "methods"
    evidence = [{ "criterion_id" => criterion, "proposed_state" => "confirmed",
      "value" => ["Studio lighting"], "reason" => nil, "source_ids" => ["Q-1"] }]
    draft = @discovery.preview_evidence!(source_digest: @digest, base_revision: first.version,
      candidates: evidence).fetch("draft")
    enriched = @discovery.save_adaptive_review!(source_digest: @digest, base_revision: first.version,
      candidates: evidence, expected_digest: draft.fetch("digest"),
      decisions: draft.fetch("candidates").to_h { |candidate| [candidate.fetch("id"), "accept"] }, confirmation: true)
    changed = proposal
    changed.fetch("services").sole["scope"] = "One subject with studio lighting setup"
    changed.fetch("services").sole.fetch("criterion_ids") << criterion
    updated_preview = nil
    mock_provider(changed, requests, response_id: "response-opportunity-replacement-fictional") do
      updated_preview = @service.generate!(**args.merge(base_revision: enriched.version), paid_consent: true)
    end
    fresh = updated_preview.fetch("services").sole
    assert_equal id, fresh.fetch("id")
    refute_equal original, fresh
    assert_equal 2, requests.size
    assert_equal 2, @profile.ai_spend_entries.count
    replacement_entry = @profile.ai_spend_entries.where.not(id: original_entry.id).sole
    assert_equal "settled", replacement_entry.status
    assert_equal "response-opportunity-replacement-fictional", replacement_entry.provider_response_id
    ledger_before = @profile.ai_spend_entries.order(:id).map { |entry| entry.attributes.deep_dup }

    Generation.stub(:enabled?, false) do
      Net::HTTP.stub(:start, ->(*) { flunk "Commercial review and lifecycle must not call provider" }) do
        assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)",
          "AiSpendEntry.sum(:charged_ticks)", "ServiceOffering.count", "ProfessionalContextSnapshot.count"] do
          reviewed = @discovery.apply_adaptive_commercial_review!(**review_args,
            base_revision: enriched.version, expected_digest: updated_preview.fetch("digest"))
          assert_equal original_retained, reviewed.payload.fetch("commercial_candidates").fetch(id)
          assert_equal "existing_preserved", reviewed.payload.dig("commercial_reviews", replacement_entry.request_digest,
            "decisions", id, "outcome")
          prior_handoff = @discovery.adaptive_commercial_handoff!(source_digest: @digest,
            base_revision: reviewed.version, candidate_ids: [id])
          assert_equal 0, prior_handoff.fetch("current_count")
          refute prior_handoff.fetch("candidates").sole.key?("candidate")
          command = { source_digest: @digest, base_revision: reviewed.version, candidate_id: id,
            expected_candidate_digest: original_retained.fetch("candidate_digest"),
            review_request_digest: replacement_entry.request_digest,
            expected_replacement_digest: GuidedDiscovery::Plan.digest(fresh), confirmation: true }
          assert_raises(Discovery::Invalid) { @discovery.replace_adaptive_commercial_candidate!(**command.merge(confirmation: false)) }
          assert_raises(Discovery::Invalid) { @discovery.replace_adaptive_commercial_candidate!(**command.merge(expected_candidate_digest: "f" * 64)) }
          assert_raises(Discovery::Invalid) { @discovery.replace_adaptive_commercial_candidate!(**command.merge(expected_replacement_digest: "f" * 64)) }
          assert_raises(Discovery::Invalid) { @discovery.replace_adaptive_commercial_candidate!(**command.merge(review_request_digest: original_entry.request_digest)) }
          assert_raises(Discovery::Conflict) { @discovery.replace_adaptive_commercial_candidate!(**command.merge(base_revision: enriched.version)) }
          assert_raises(ActiveRecord::RecordNotFound) do
            Discovery.new(owner: make_test_owner("foreign-commercial-replacement@example.test"), profile: @profile)
          end
          replaced = nil
          assert_difference ["ProfessionalDiscoveryRevision.count", "DomainOutboxEvent.count", "ActivityEvent.count"], 1 do
            replaced = @discovery.replace_adaptive_commercial_candidate!(**command)
            assert_equal replaced.id, @discovery.replace_adaptive_commercial_candidate!(**command).id
          end
          assert_equal first_payload, first.reload.payload
          assert_equal original_retained, reviewed.reload.payload.fetch("commercial_candidates").fetch(id)
          assert_equal reviewed.payload.fetch("commercial_reviews"), replaced.payload.fetch("commercial_reviews")
          assert_equal reviewed.payload.fetch("reviews"), replaced.payload.fetch("reviews")
          assert_equal reviewed.payload.fetch("entities"), replaced.payload.fetch("entities")
          assert_equal fresh, replaced.payload.dig("commercial_candidates", id, "candidate")
          handoff = @discovery.adaptive_commercial_handoff!(source_digest: @digest,
            base_revision: replaced.version, candidate_ids: [id])
          assert_equal 1, handoff.fetch("current_count")
          assert_equal fresh, handoff.fetch("candidates").sole.fetch("candidate")
          refute handoff.fetch("compiler_ready")
          refute handoff.fetch("publication_allowed")
          refute handoff.fetch("candidates").sole.fetch("canonical_fact")
          assert_raises(Discovery::Invalid) do
            @discovery.replace_adaptive_commercial_candidate!(**command.merge(base_revision: replaced.version))
          end
          revoked = @discovery.revoke_adaptive_commercial_candidate!(source_digest: @digest,
            base_revision: replaced.version, candidate_id: id,
            expected_candidate_digest: GuidedDiscovery::Plan.digest(fresh), confirmation: true)
          assert_empty revoked.payload.fetch("commercial_candidates")
          assert_equal fresh, replaced.reload.payload.dig("commercial_candidates", id, "candidate")
          assert_raises(Discovery::Invalid) do
            @discovery.adaptive_commercial_handoff!(source_digest: @digest, base_revision: revoked.version, candidate_ids: [id])
          end
        end
      end
    end
    assert_equal ledger_before, @profile.ai_spend_entries.order(:id).map(&:attributes)
    assert_equal 2, requests.size
  end
end
