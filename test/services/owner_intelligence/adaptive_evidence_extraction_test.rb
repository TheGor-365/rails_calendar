require "test_helper"
require_relative "../../support/owner_service_catalogue_test_data"

class AdaptiveEvidenceExtractionTest < ActiveSupport::TestCase
  include OwnerServiceCatalogueTestData
  Extraction = OwnerIntelligence::AdaptiveEvidenceExtraction
  Discovery = OwnerIntelligence::ProfessionalDiscovery
  Generation = OwnerIntelligence::AdaptiveDiscoveryGeneration

  setup do
    @owner = make_test_owner("adaptive-extraction@example.test")
    @profile = @owner.create_owner_workspace!.create_professional_profile!
    @discovery = Discovery.new(owner: @owner, profile: @profile)
    current = @discovery.read
    row = @discovery.start_adaptive!(source_digest: current.fetch("source_digest"),
      base_revision: 0, locale: "en", confirmation: true)
    @digest = row.source_digest
    packet = @discovery.adaptive_provider_context!(source_digest: @digest, base_revision: row.version)
    target = JSON.parse(packet.fetch("input")).fetch("targets").find { |item| item["criterion_id"] == "identity:professions" }
    row = @discovery.append_adaptive_round!(source_digest: @digest, base_revision: row.version,
      proposal: { "questions" => [{ "criterion_id" => target.fetch("criterion_id"), "attempt_key" => target.fetch("attempt_key"),
        "text" => "Which professions?", "multiple" => true, "options" => ["Photography", "Tailoring"], "source_ids" => [] }] })
    @row = @discovery.save_adaptive_answer!(source_digest: @digest, base_revision: row.version,
      question_id: "Q-1", selected: ["O-1"], note: "Portrait photography")
    @service = Extraction.new(owner: @owner, profile: @profile)
    @old_key = ENV["XAI_API_KEY"]
    ENV["XAI_API_KEY"] = "xai-synthetic-test-only-no-network-key"
  end

  teardown do
    ENV["XAI_API_KEY"] = @old_key
  end

  def args
    { source_digest: @digest, base_revision: @row.version, question_ids: ["Q-1"] }
  end

  def proposal
    { "candidates" => [], "entities" => [{ "kind" => "profession", "label" => "Photographer", "source_ids" => ["Q-1"] }] }
  end
  def disposition_decisions(preview, decisions = {})
    preview.fetch("source_dispositions").to_h { |row| [row.fetch("id"), "accept"] }.merge(decisions)
  end

  def source_complete(result, prepared)
    return result unless prepared[:source_disposition_version]
    answers = JSON.parse(prepared.fetch(:packet).fetch("input")).fetch("answers")
    cited = (result.fetch("candidates") + result.fetch("entities")).flat_map { |row| row.fetch("source_ids") }.uniq
    result.merge("source_dispositions" => answers.map do |row|
      id = row.dig("answer", "id")
      { "source_id" => id, "disposition" => cited.include?(id) ? "facts_proposed" : "no_material_fact",
        "reason" => cited.include?(id) ? "Supports a proposed item." : "No additional material fact was identified.",
        "related_source_ids" => [] }
    end)
  end

  def mock_provider(result, requests, before_response: nil, source_dispositions: true)
    http = Object.new
    http.define_singleton_method(:request) do |req|
      payload = JSON.parse(req.body)
      requests << payload
      provider_result = result.deep_dup
      if source_dispositions && !provider_result.key?("source_dispositions")
        input = JSON.parse(payload.fetch("input").last.fetch("content"))
        answers = input.fetch("answers")
        cited = (provider_result.fetch("candidates") + provider_result.fetch("entities"))
          .flat_map { |row| row.fetch("source_ids") }.uniq
        provider_result["source_dispositions"] = answers.map do |row|
          id = row.dig("answer", "id")
          { "source_id" => id, "disposition" => cited.include?(id) ? "facts_proposed" : "no_material_fact",
            "reason" => cited.include?(id) ? "Supports a proposed item." : "No additional material fact was identified.",
            "related_source_ids" => [] }
        end
      end
      response_body = JSON.generate(status: "completed", id: "response-extraction-fictional",
        output: [{ type: "message", content: [{ type: "output_text", text: JSON.generate(provider_result) }] }],
        usage: { cost_in_usd_ticks: 100_000, input_tokens: 100, output_tokens: 50 })
      before_response&.call
      Struct.new(:code, :body).new("200", response_body)
    end
    Extraction.stub(:enabled?, true) do
      Net::HTTP.stub(:start, ->(*_args, **_kwargs, &block) { block.call(http) }) { yield }
    end
  end

  test "profession relation extraction schema permits only selected profession identities" do
    criterion = "hard_skills:skill:E-rails:profession_refs"
    rows = [{ "criterion_id" => criterion, "field" => "profession_refs",
      "answer" => { "id" => "Q-8", "disposition" => "selected" },
      "profession_refs" => [{ "id" => "E-developer", "label" => "Rails developer" }] }]
    branches = @service.send(:typed_schema_for, rows).dig(:properties, :candidates, :items, :anyOf)
    positive = branches.find { |branch| branch.dig(:properties, :proposed_state, :enum) == ["confirmed"] }
    assert_equal ["E-developer"], positive.dig(:properties, :value, :items, :enum)
    assert_equal ["Q-8"], positive.dig(:properties, :source_ids, :items, :enum)
    rows.first["profession_refs"] = []
    branches = @service.send(:typed_schema_for, rows).dig(:properties, :candidates, :items, :anyOf)
    refute branches.any? { |branch| branch.dig(:properties, :proposed_state, :enum) == ["confirmed"] }
  end

  test "preflight is free and disabled provider or missing consent cannot charge" do
    requests = []
    assert_no_difference ["AiSpendEntry.count", "ProfessionalDiscoveryRevision.count", "IntakeAiQuota.sum(:call_count)"] do
      Extraction.stub(:enabled?, false) do
        assert_equal "provider_off", @service.attempt_state(**args)
        assert_raises(Extraction::Unavailable) { @service.extract!(**args, paid_consent: true) }
      end
      mock_provider(proposal, requests) do
        assert_equal "available", @service.attempt_state(**args)
        assert_raises(Extraction::Unavailable) { @service.extract!(**args, paid_consent: "true") }
        assert_raises(Discovery::Invalid) { @service.extract!(**args.merge(question_ids: ["Q-999"]), paid_consent: true) }
      end
    end
    assert_empty requests
  end

  test "exact extraction replay and recovery are free and proposals do not register entities" do
    requests = []
    preview = nil
    assert_no_difference ["ProfessionalDiscoveryRevision.count", "ProfessionalContextSnapshot.count", "ServiceOffering.count"] do
      mock_provider(proposal, requests) do
        assert_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"], 1 do
          preview = @service.extract!(**args, paid_consent: true)
          assert_equal "proposed", preview.fetch("entity_proposals").sole.fetch("state")
          assert_equal preview, @service.extract!(**args, paid_consent: true)
        end
      end
      Extraction.stub(:enabled?, false) do
        Net::HTTP.stub(:start, ->(*) { flunk "Recovery must not call provider" }) do
          assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"] do
            assert_equal "recoverable", @service.attempt_state(**args)
            assert_equal preview, Extraction.new(owner: @owner, profile: @profile).recover!(**args)
          end
        end
      end
    end
    assert_equal 1, requests.size
    assert_equal false, requests.first.fetch("store")
    assert_equal [], requests.first.fetch("tools")
    assert_equal Extraction::VERSION, requests.first.dig("text", "format", "name")
    assert_includes requests.first.dig("input", 1, "content"), "Portrait photography"
    entry = @profile.ai_spend_entries.sole
    assert_equal "settled", entry.status
    assert_equal 100_000, entry.charged_ticks
    refute entry.result.key?("input")
    assert_empty @discovery.read.dig("plan", "entities")
    assert_equal "draft", @profile.reload.onboarding_state
  end

  test "settled unreviewed extraction recovers across unrelated revisions with fresh explicit review and no second charge" do
    requests = []
    original = nil
    mock_provider(proposal, requests) { original = @service.extract!(**args, paid_consent: true) }
    entry = @profile.ai_spend_entries.sole
    original_result = entry.result.deep_dup
    packet = @discovery.adaptive_provider_context!(source_digest: @digest, base_revision: @row.version)
    target = JSON.parse(packet.fetch("input")).fetch("targets").find { |item| item["criterion_id"] != "identity:professions" }
    row = @discovery.append_adaptive_round!(source_digest: @digest, base_revision: @row.version,
      proposal: { "questions" => [{ "criterion_id" => target.fetch("criterion_id"), "attempt_key" => target.fetch("attempt_key"),
        "text" => "What additional professional evidence is available?", "multiple" => false,
        "options" => ["Available", "Not available"], "source_ids" => [] }] })
    row = @discovery.save_adaptive_answer!(source_digest: @digest, base_revision: row.version,
      question_id: "Q-2", selected: ["O-1"], note: "")
    fresh = args.merge(base_revision: row.version)
    mixed = fresh.merge(question_ids: ["Q-1", "Q-2"])
    mock_provider(proposal, requests) do
      assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ProfessionalDiscoveryRevision.count"] do
        assert_equal "recoverable_previous", @service.attempt_state(**fresh)
        assert_equal "pending_overlap", @service.attempt_state(**mixed)
        assert_raises(Extraction::Unavailable) { @service.extract!(**fresh, paid_consent: true) }
        assert_raises(Extraction::Unavailable) { @service.extract!(**mixed, paid_consent: true) }
        assert_raises(Extraction::Unavailable) { @service.recover!(**mixed) }
      end
    end
    recovered = nil
    applied = nil
    Extraction.stub(:enabled?, false) do
      Net::HTTP.stub(:start, ->(*) { flunk "Historical recovery must not call provider" }) do
        assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ProfessionalContextSnapshot.count", "ServiceOffering.count"] do
          assert_no_difference "ProfessionalDiscoveryRevision.count" do
            recovered = @service.recover!(**fresh)
            assert_equal recovered, @service.recover!(**fresh)
            refute_equal original.fetch("digest"), recovered.fetch("digest")
            assert_equal row.digest, recovered.dig("draft", "revision_digest")
            assert_equal entry.request_digest, recovered.dig("recovered_from", "request_digest")
            assert_equal original.fetch("packet_digest"), recovered.dig("recovered_from", "packet_digest")
            assert_empty row.reload.payload.fetch("entities")
            decisions = disposition_decisions(recovered, { recovered.fetch("entity_proposals").sole.fetch("id") => "accept" })
            assert_raises(Discovery::Conflict) do
              @discovery.apply_adaptive_extraction!(**fresh, expected_digest: original.fetch("digest"), decisions: decisions, confirmation: true)
            end
          end
          decisions = disposition_decisions(recovered, { recovered.fetch("entity_proposals").sole.fetch("id") => "accept" })
          review = fresh.merge(expected_digest: recovered.fetch("digest"), decisions: decisions, confirmation: true)
          assert_difference "ProfessionalDiscoveryRevision.count", 1 do
            applied = @discovery.apply_adaptive_extraction!(**review)
            assert_equal applied.id, @discovery.apply_adaptive_extraction!(**review).id
          end
          record = applied.payload.fetch("extraction_reviews").fetch(recovered.fetch("packet_digest"))
          assert_equal recovered.fetch("recovered_from"), record.fetch("recovered_from")
          assert_equal "Photographer", applied.payload.fetch("entities").sole.fetch("label")
          assert_equal "reviewed", @service.attempt_state(**fresh.merge(base_revision: applied.version))
        end
      end
    end
    assert_equal original_result, entry.reload.result
    assert_equal 100_000, entry.charged_ticks
    assert_equal 1, requests.size
  end

  test "explicit unchanged subset of a paid batch recovers without importing changed answer proposals" do
    packet = @discovery.adaptive_provider_context!(source_digest: @digest, base_revision: @row.version)
    target = JSON.parse(packet.fetch("input")).fetch("targets").find { |item| item["criterion_id"] == "client_fit:exclusions" }
    row = @discovery.append_adaptive_round!(source_digest: @digest, base_revision: @row.version,
      proposal: { "questions" => [{ "criterion_id" => target.fetch("criterion_id"), "attempt_key" => target.fetch("attempt_key"),
        "text" => "Which jobs are outside your scope?", "multiple" => false,
        "options" => ["Exclude events", "Consider events"], "source_ids" => [] }] })
    @row = @discovery.save_adaptive_answer!(source_digest: @digest, base_revision: row.version,
      question_id: "Q-2", selected: ["O-1"], note: "")
    mixed = proposal.merge("candidates" => [
      { "criterion_id" => "client_fit:exclusions", "proposed_state" => "confirmed",
        "value" => "Exclude events", "reason" => nil, "source_ids" => ["Q-2"] }
    ])
    requests = []
    original = nil
    mock_provider(mixed, requests) { original = @service.extract!(**args.merge(question_ids: ["Q-1", "Q-2"]), paid_consent: true) }
    entry = @profile.ai_spend_entries.sole
    old_result = entry.result.deep_dup
    changed = @discovery.save_adaptive_answer!(source_digest: @digest, base_revision: @row.version,
      question_id: "Q-2", selected: ["O-2"], note: "")
    fresh = args.merge(base_revision: changed.version)
    mock_provider(proposal, requests) do
      assert_equal "recoverable_previous", @service.attempt_state(**fresh)
      assert_equal "pending_overlap", @service.attempt_state(**fresh.merge(question_ids: ["Q-1", "Q-2"]))
      assert_equal "available", @service.attempt_state(**fresh.merge(question_ids: ["Q-2"]))
      assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"] do
        assert_raises(Extraction::Unavailable) { @service.extract!(**fresh, paid_consent: true) }
      end
    end
    Extraction.stub(:enabled?, false) do
      Net::HTTP.stub(:start, ->(*) { flunk "Subset recovery must not call provider" }) do
        assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ProfessionalContextSnapshot.count", "ServiceOffering.count"] do
          preview = @service.recover!(**fresh)
          assert_equal [preview], @service.recovery_options!(**fresh)
          assert_equal ["Q-2"], preview.dig("recovered_from", "omitted_question_ids")
          assert_equal 1, preview.dig("recovered_from", "omitted_candidate_count")
          assert_equal 0, preview.dig("recovered_from", "omitted_entity_count")
          assert_equal original.fetch("packet_digest"), preview.dig("recovered_from", "packet_digest")
          assert_empty preview.dig("draft", "candidates")
          assert_empty changed.reload.payload.fetch("entities")
          decisions = disposition_decisions(preview, { preview.fetch("entity_proposals").sole.fetch("id") => "accept" })
          review = fresh.merge(expected_digest: preview.fetch("digest"), decisions: decisions, confirmation: true,
            recovery_request_digest: entry.request_digest)
          assert_raises(Discovery::Invalid) { @discovery.apply_adaptive_extraction!(**review.merge(recovery_request_digest: "f" * 64)) }
          assert_raises(Discovery::Invalid) { @discovery.apply_adaptive_extraction!(**review.merge(confirmation: false)) }
          applied = @discovery.apply_adaptive_extraction!(**review)
          assert_equal applied.id, @discovery.apply_adaptive_extraction!(**review).id
          assert_empty applied.payload.fetch("reviews")
          record = applied.payload.fetch("extraction_reviews").fetch(preview.fetch("packet_digest"))
          assert_equal ["Q-1"], record.fetch("answer_refs").map { |ref| ref.fetch("id") }
          assert_equal preview.fetch("recovered_from"), record.fetch("recovered_from")
          assert_equal "reviewed", @service.attempt_state(**fresh.merge(base_revision: applied.version))
          assert_equal "provider_off", @service.attempt_state(**fresh.merge(base_revision: applied.version, question_ids: ["Q-2"]))
        end
      end
    end
    assert_equal old_result, entry.reload.result
    assert_equal 1, requests.size
  end

  test "multiple valid historical results require explicit exact recovery choice" do
    requests = []
    mock_provider(proposal, requests) { @service.extract!(**args, paid_consent: true) }
    first = @profile.ai_spend_entries.sole
    packet = @discovery.adaptive_provider_context!(source_digest: @digest, base_revision: @row.version)
    target = JSON.parse(packet.fetch("input")).fetch("targets").find { |item| item["criterion_id"] != "identity:professions" }
    row = @discovery.append_adaptive_round!(source_digest: @digest, base_revision: @row.version,
      proposal: { "questions" => [{ "criterion_id" => target.fetch("criterion_id"), "attempt_key" => target.fetch("attempt_key"),
        "text" => "What other experience is relevant?", "multiple" => false,
        "options" => ["Available", "Not available"], "source_ids" => [] }] })
    # Simulate a legitimate historical duplicate from before the new guard;
    # never bypass the guard in application code or make a second HTTP call.
    historical = @service.send(:prepare, **args.merge(base_revision: row.version))
    second, = AiSpendLedger.reserve!(professional_profile: @profile, operation: Extraction::VERSION,
      model: OwnerIntelligence::Grok::MODEL, request_digest: historical.fetch(:fingerprint))
    historical_answers = JSON.parse(historical.fetch(:packet).fetch("input")).fetch("answers")
    source_dispositions = historical_answers.map do |item|
      { "source_id" => item.dig("answer", "id"), "disposition" => "no_material_fact",
        "reason" => "No additional material fact was identified.", "related_source_ids" => [] }
    end
    alternative = { "candidates" => [], "entities" => [], "source_dispositions" => source_dispositions }
    AiSpendLedger.settle!(entry: second, response: { "usage" => { "cost_in_usd_ticks" => 100_000 } },
      result: { "binding" => historical.fetch(:binding), "outcome" => "preview", "proposal" => alternative })
    current = @discovery.save_adaptive_answer!(source_digest: @digest, base_revision: row.version,
      question_id: "Q-2", selected: ["O-1"], note: "")
    fresh = args.merge(base_revision: current.version)
    mock_provider(proposal, requests) do
      assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"] do
        assert_equal "reconciliation_required", @service.attempt_state(**fresh)
        assert_raises(Extraction::Unavailable) { @service.extract!(**fresh, paid_consent: true) }
        assert_raises(Extraction::Unavailable) { @service.recover!(**fresh) }
        options = @service.recovery_options!(**fresh)
        assert_equal [first.request_digest, second.request_digest], options.map { |option| option.dig("recovered_from", "request_digest") }
        assert_equal options.first, @service.recover!(**fresh, recovery_request_digest: first.request_digest)
        assert_raises(Extraction::Unavailable) { @service.recover!(**fresh, recovery_request_digest: "f" * 64) }
        chosen = options.last
        assert_empty chosen.fetch("entity_proposals")
        source_decisions = chosen.fetch("source_dispositions").to_h { |item| [item.fetch("id"), "accept"] }
        review = fresh.merge(expected_digest: chosen.fetch("digest"), decisions: source_decisions, confirmation: true,
          recovery_request_digest: second.request_digest)
        assert_raises(Discovery::Conflict) { @discovery.apply_adaptive_extraction!(**review.merge(recovery_request_digest: first.request_digest)) }
        applied = @discovery.apply_adaptive_extraction!(**review)
        assert_equal applied.id, @discovery.apply_adaptive_extraction!(**review).id
        assert_empty applied.payload.fetch("entities")
        assert_equal "reviewed", @service.attempt_state(**fresh.merge(base_revision: applied.version))
        assert_empty @service.recovery_options!(**fresh.merge(base_revision: applied.version))
      end
    end
    assert_equal 1, requests.size
    assert_equal 200_000, @profile.ai_spend_entries.sum(:charged_ticks)
  end

  test "prior invalid settled extraction cannot charge unchanged answers again but corrected answers can be processed" do
    requests = []
    bad = proposal
    bad.fetch("entities").first["source_ids"] = ["Q-999"]
    mock_provider(bad, requests) { assert_raises(Extraction::Unavailable) { @service.extract!(**args, paid_consent: true) } }
    packet = @discovery.adaptive_provider_context!(source_digest: @digest, base_revision: @row.version)
    target = JSON.parse(packet.fetch("input")).fetch("targets").find { |item| item["criterion_id"] != "identity:professions" }
    row = @discovery.append_adaptive_round!(source_digest: @digest, base_revision: @row.version,
      proposal: { "questions" => [{ "criterion_id" => target.fetch("criterion_id"), "attempt_key" => target.fetch("attempt_key"),
        "text" => "Which additional work is possible?", "multiple" => false,
        "options" => ["Available", "Not available"], "source_ids" => [] }] })
    fresh = args.merge(base_revision: row.version)
    mock_provider(proposal, requests) do
      assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"] do
        assert_equal "invalid_result", @service.attempt_state(**fresh)
        assert_raises(Extraction::Unavailable) { @service.extract!(**fresh, paid_consent: true) }
        assert_raises(Extraction::Unavailable) { @service.recover!(**fresh) }
      end
      changed = @discovery.save_adaptive_answer!(source_digest: @digest, base_revision: row.version,
        question_id: "Q-1", selected: ["O-2"], note: "")
      corrected = args.merge(base_revision: changed.version)
      assert_equal "available", @service.attempt_state(**corrected)
      assert_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"], 1 do
        @service.extract!(**corrected, paid_consent: true)
      end
    end
    assert_equal 2, requests.size
  end

  test "typed contract scopes inventory source and candidate states to exact criterion" do
    prepared = @service.send(:prepare, **args)
    assert_equal Extraction::CONTRACT, prepared.dig(:binding, "contract")
    schema = prepared.fetch(:schema)
    candidates = schema.dig(:properties, :candidates, :items, :anyOf)
    assert_equal [%w[unknown delegated]], candidates.map { |branch| branch.dig(:properties, :proposed_state, :enum) }
    entity = schema.dig(:properties, :entities, :items, :anyOf).sole
    assert_equal ["profession"], entity.dig(:properties, :kind, :enum)
    assert_equal ["Q-1"], entity.dig(:properties, :source_ids, :items, :enum)
  end

  test "discussion source permits only unknown null candidates and no entities" do
    rows = [{ "criterion_id" => "finance:pricing", "field" => "pricing",
      "answer" => { "id" => "Q-1", "disposition" => "discuss" } }]
    schema = @service.send(:typed_schema_for, rows)
    branches = schema.dig(:properties, :candidates, :items, :anyOf)
    assert_equal [["unknown"]], branches.map { |branch| branch.dig(:properties, :proposed_state, :enum) }
    assert_equal "null", branches.sole.dig(:properties, :value, :type)
    assert_equal 0, schema.dig(:properties, :entities, :maxItems)
    rows << { "criterion_id" => "finance:pricing", "field" => "pricing",
      "answer" => { "id" => "Q-2", "disposition" => "selected" } }
    branches = @service.send(:typed_schema_for, rows).dig(:properties, :candidates, :items, :anyOf)
    branches.each do |branch|
      states = branch.dig(:properties, :proposed_state, :enum)
      ids = branch.dig(:properties, :source_ids, :items, :enum)
      assert_equal states == ["unknown"], ids.include?("Q-1")
    end
  end

  test "conditional choice source permits only unknown null and cannot create entities" do
    rows = [{ "criterion_id" => "finance:pricing", "field" => "pricing",
      "answer" => { "id" => "Q-1", "disposition" => "conditional" } }]
    schema = @service.send(:typed_schema_for, rows)
    branches = schema.dig(:properties, :candidates, :items, :anyOf)
    assert_equal [["unknown"]], branches.map { |branch| branch.dig(:properties, :proposed_state, :enum) }
    assert_equal "null", branches.sole.dig(:properties, :value, :type)
    assert_equal 0, schema.dig(:properties, :entities, :maxItems)
    rows << { "criterion_id" => "finance:pricing", "field" => "pricing",
      "answer" => { "id" => "Q-2", "disposition" => "selected" } }
    branches = @service.send(:typed_schema_for, rows).dig(:properties, :candidates, :items, :anyOf)
    branches.each do |branch|
      states = branch.dig(:properties, :proposed_state, :enum)
      ids = branch.dig(:properties, :source_ids, :items, :enum)
      assert_equal states == ["unknown"], ids.include?("Q-1")
    end
  end

  test "settled invalid legacy contract permits only one corrected exact development request" do
    basis = @discovery.adaptive_extraction_basis!(**args)
    old = @service.send(:prepare_basis, basis, contract: nil)
    entry, = AiSpendLedger.reserve!(professional_profile: @profile, operation: Extraction::VERSION,
      model: OwnerIntelligence::Grok::MODEL, request_digest: old.fetch(:fingerprint))
    AiSpendLedger.settle!(entry: entry, response: { "id" => "legacy-fixture", "usage" => { "cost_in_usd_ticks" => 100_000 } },
      result: { "binding" => old.fetch(:binding), "outcome" => "invalid_result" })
    original = entry.result.deep_dup
    bad = proposal
    bad.fetch("entities").first["source_ids"] = ["Q-999"]
    requests = []
    mock_provider(bad, requests) do
      assert_equal "invalid_result", @service.attempt_state(**args)
      assert_raises(Extraction::Unavailable) { @service.extract!(**args, paid_consent: true) }
      DevelopmentAiPolicy.stub(:uncapped?, true) do
        assert_equal "available", @service.attempt_state(**args)
        assert_difference "AiSpendEntry.count", 1 do
          assert_raises(Extraction::Unavailable) { @service.extract!(**args, paid_consent: true) }
        end
        assert_equal "invalid_result", @service.attempt_state(**args)
        assert_raises(Extraction::Unavailable) { @service.extract!(**args, paid_consent: true) }
      end
    end
    assert_equal 1, requests.size
    assert_equal original, entry.reload.result
    assert_equal 200_000, @profile.ai_spend_entries.sum(:charged_ticks)
    assert_equal "invalid_result", @service.attempt_state(**args)
  end

  test "historical valid exact preview keeps its original digest without a provider call" do
    basis = @discovery.adaptive_extraction_basis!(**args)
    old = @service.send(:prepare_basis, basis, contract: nil)
    entry, = AiSpendLedger.reserve!(professional_profile: @profile, operation: Extraction::VERSION,
      model: OwnerIntelligence::Grok::MODEL, request_digest: old.fetch(:fingerprint))
    AiSpendLedger.settle!(entry: entry, response: { "usage" => { "cost_in_usd_ticks" => 100_000 } },
      result: { "binding" => old.fetch(:binding), "outcome" => "preview", "proposal" => proposal })
    expected = @service.send(:validate!, old, proposal)
    DevelopmentAiPolicy.stub(:uncapped?, true) do
      Extraction.stub(:enabled?, false) do
        Net::HTTP.stub(:start, ->(*) { flunk "No provider for legacy recovery" }) do
          assert_equal "recoverable", @service.attempt_state(**args)
          assert_equal expected, @service.recover!(**args)
        end
      end
    end
  end

  test "invalid semantic proposal retains actual cost but is not recoverable" do
    requests = []
    bad = proposal
    bad.fetch("entities").first["source_ids"] = ["Q-999"]
    mock_provider(bad, requests) do
      assert_no_difference "ProfessionalDiscoveryRevision.count" do
        2.times { assert_raises(Extraction::Unavailable) { @service.extract!(**args, paid_consent: true) } }
        assert_equal "invalid_result", @service.attempt_state(**args)
        assert_raises(Extraction::Unavailable) { @service.recover!(**args) }
      end
    end
    assert_equal 1, requests.size
    entry = @profile.ai_spend_entries.sole
    assert_equal "settled", entry.status
    assert_equal 100_000, entry.charged_ticks
    refute entry.result.key?("proposal")
    assert_equal "invalid_result", entry.result.fetch("outcome")
    assert_equal "entity_source_scope", entry.result.fetch("reason_code")
    assert_equal %w[binding outcome reason_code], entry.result.keys.sort
    refute_includes entry.result.to_json, "Photographer"
    refute_includes entry.result.to_json, "Q-999"
  end

  test "answer correction during provider call retains charge and blocks stale preview" do
    requests = []
    mutate = -> { @discovery.save_adaptive_answer!(source_digest: @digest, base_revision: @row.version,
      question_id: "Q-1", selected: ["O-2"], note: "") }
    mock_provider(proposal, requests, before_response: mutate) do
      assert_raises(Discovery::Conflict) { @service.extract!(**args, paid_consent: true) }
    end
    assert_equal "settled", @profile.ai_spend_entries.sole.status
    assert_equal "stale", @service.attempt_state(**args)
    assert_raises(Discovery::Conflict) { @service.recover!(**args) }
    assert_equal ["O-2"], @discovery.read.dig("plan", "answers", "Q-1", "selected")
    assert_empty @discovery.read.dig("plan", "entities")
  end

  test "ambiguous transport blocks both V2 paid operations without retry" do
    calls = 0
    Extraction.stub(:enabled?, true) do
      Net::HTTP.stub(:start, ->(*_args, **_kwargs) { calls += 1; raise Timeout::Error }) do
        2.times { assert_raises(Extraction::Unavailable) { @service.extract!(**args, paid_consent: true) } }
        assert_equal "uncertain", @service.attempt_state(**args)
        gen = Generation.new(owner: @owner, profile: @profile)
        Generation.stub(:enabled?, true) do
          assert_raises(Generation::Unavailable) do
            gen.generate!(**args.except(:question_ids), locale: "en", paid_consent: true)
          end
        end
      end
    end
    assert_equal 1, calls
    assert_equal "uncertain", @profile.ai_spend_entries.sole.status
  end

  test "uncertain question operation blocks new extraction without reserve" do
    entry, = AiSpendLedger.reserve!(professional_profile: @profile, operation: Generation::VERSION,
      model: OwnerIntelligence::Grok::MODEL, request_digest: "a" * 64)
    AiSpendLedger.uncertain!(entry: entry)
    mock_provider(proposal, []) do
      assert_equal "blocked", @service.attempt_state(**args)
      assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"] do
        assert_raises(Extraction::Unavailable) { @service.extract!(**args, paid_consent: true) }
      end
    end
  end

  def ready_skill_example(field: "evidence", options: nil, selected: ["O-1"], note: "", multiple: false)
    binding = { source_digest: @digest, base_revision: @row.version }
    targets = JSON.parse(@discovery.adaptive_provider_context!(**binding).fetch("input")).fetch("targets")
    target = targets.find { |item| item.fetch("criterion_id") == "hard_skills:skill_inventory" }
    assert target
    row = @discovery.append_adaptive_round!(**binding, proposal: { "questions" => [
      { "criterion_id" => target.fetch("criterion_id"), "attempt_key" => target.fetch("attempt_key"),
        "text" => "Which actual skills do you use?", "options" => ["Portrait lighting", "Tailoring"],
        "multiple" => true, "source_ids" => [] }
    ] })
    row = @discovery.save_adaptive_answer!(**binding.merge(base_revision: row.version),
      question_id: "Q-2", selected: ["O-1"], note: "")
    row = @discovery.register_adaptive_entities!(**binding.merge(base_revision: row.version), confirmation: true,
      declarations: [{ "kind" => "skill", "label" => "Portrait lighting", "source_ids" => ["Q-2"] }])
    skill = row.payload.fetch("entities").sole.fetch("id")
    criterion = "hard_skills:skill:#{skill}:#{field}"
    candidates = [{ "criterion_id" => "hard_skills:skill_inventory", "proposed_state" => "confirmed",
      "value" => [skill], "reason" => nil, "source_ids" => ["Q-2"] }]
    binding = binding.merge(base_revision: row.version)
    draft = @discovery.preview_evidence!(**binding, candidates: candidates).fetch("draft")
    row = @discovery.save_adaptive_review!(**binding, candidates: candidates, expected_digest: draft.fetch("digest"),
      decisions: { draft.fetch("candidates").sole.fetch("id") => "accept" }, confirmation: true)
    target = nil
    8.times do
      binding = binding.merge(base_revision: row.version)
      targets = JSON.parse(@discovery.adaptive_provider_context!(**binding).fetch("input")).fetch("targets")
      target = targets.find { |item| item.fetch("criterion_id") == criterion }
      break if target
      row = @discovery.append_adaptive_round!(**binding, proposal: { "questions" => [] })
    end
    assert target, "Expected skill #{field} target"
    example = "Adjusted a single flash and corrected a shadow in a practice portrait"
    row = @discovery.append_adaptive_round!(**binding, proposal: { "questions" => [
      { "criterion_id" => criterion, "attempt_key" => target.fetch("attempt_key"),
        "text" => (field == "evidence" ? "Which concrete portrait lighting task did you perform?" : "Which concrete portrait lighting #{field} information applies?"),
        "options" => options || [example, "No concrete example"], "multiple" => multiple, "source_ids" => [] }
    ] })
    @row = @discovery.save_adaptive_answer!(**binding.merge(base_revision: row.version),
      question_id: "Q-3", selected: selected, note: note)
    [args.merge(question_ids: ["Q-3"]), criterion, example]
  end

  test "exact owner skill example can be extracted and reviewed but remains an evidence gap" do
    extraction_args, criterion, example = ready_skill_example
    basis = @discovery.adaptive_extraction_basis!(**extraction_args)
    prior = @service.send(:prepare_basis, basis, contract: Extraction::CONTRACT)
    current = @service.send(:prepare_basis, basis)
    assert_equal Extraction::SKILL_EXAMPLE_CONTRACT, current.fetch(:binding).fetch("contract")
    refute_equal prior.fetch(:fingerprint), current.fetch(:fingerprint)
    branches = current.fetch(:schema).dig(:properties, :candidates, :items, :anyOf)
    positive = branches.find { |branch| branch.dig(:properties, :proposed_state, :enum) == ["confirmed"] }
    assert_equal [example], positive.dig(:properties, :value, :enum)
    refute branches.any? { |branch| branch.dig(:properties, :proposed_state, :enum).include?("supported") }
    claim = { "criterion_id" => criterion, "proposed_state" => "confirmed",
      "value" => example, "reason" => nil, "source_ids" => ["Q-3"] }
    result = { "candidates" => [claim], "entities" => [] }
    assert_raises(GuidedDiscovery::AdaptiveEvidenceContext::Invalid) { @service.send(:validate!, prior, result) }
    assert_raises(GuidedDiscovery::AdaptiveEvidenceContext::Invalid) do
      @service.send(:validate!, current, source_complete(result.merge("candidates" => [claim.merge("value" => "Invented client portrait")]), current))
    end
    assert_raises(GuidedDiscovery::AdaptiveEvidenceContext::Invalid) do
      @service.send(:validate!, current, source_complete(result.merge("candidates" => [claim.merge("proposed_state" => "supported")]), current))
    end

    requests = []
    preview = nil
    mock_provider(result, requests) do
      assert_no_difference "ProfessionalDiscoveryRevision.count" do
        assert_difference "AiSpendEntry.count", 1 do
          preview = @service.extract!(**extraction_args, paid_consent: true)
        end
      end
    end
    id = preview.fetch("draft").fetch("candidates").sole.fetch("id")
    assert_equal "proposed", preview.dig("projection", "facts").sole.fetch("state")
    applied = nil
    Extraction.stub(:enabled?, false) do
      Net::HTTP.stub(:start, ->(*) { flunk "Review cannot call provider" }) do
        assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ServiceOffering.count", "ProfessionalContextSnapshot.count"] do
          assert_difference "ProfessionalDiscoveryRevision.count", 1 do
            applied = @discovery.apply_adaptive_extraction!(**extraction_args, expected_digest: preview.fetch("digest"),
              decisions: disposition_decisions(preview, { id => "accept" }), confirmation: true)
          end
        end
      end
    end
    fact = applied.payload.dig("reviews", id, "fact")
    assert_equal "confirmed", fact.fetch("state")
    assert_equal example, fact.fetch("value")
    projection = @discovery.adaptive_context!(source_digest: @digest, base_revision: applied.version).fetch("projection")
    assert_equal "unsupported", projection.dig("quality", "checks").find { |check| check.fetch("id") == criterion }.fetch("status")
    target = projection.dig("planning", "targets").find { |row| row.fetch("criterion_id") == criterion }
    assert target
    assert_equal "request_evidence", target.fetch("action")
    corrected = @discovery.save_adaptive_answer!(source_digest: @digest, base_revision: applied.version,
      question_id: "Q-3", selected: ["O-2"], note: "")
    quality = @discovery.adaptive_context!(source_digest: @digest, base_revision: corrected.version).dig("projection", "quality")
    assert_equal "stale", quality.fetch("checks").find { |check| check.fetch("id") == criterion }.fetch("status")
    assert_equal 1, requests.size
  end

  test "settled predecessor skill evidence extraction recovers at its exact original contract without rebilling" do
    extraction_args, _criterion, _example = ready_skill_example
    basis = @discovery.adaptive_extraction_basis!(**extraction_args)
    prior = @service.send(:prepare_basis, basis, contract: Extraction::CONTRACT)
    result = { "candidates" => [], "entities" => [] }
    original_preview = @service.send(:validate!, prior, result)
    entry, fresh = AiSpendLedger.reserve!(professional_profile: @profile, operation: Extraction::VERSION,
      model: OwnerIntelligence::Grok::MODEL, request_digest: prior.fetch(:fingerprint))
    assert fresh
    AiSpendLedger.settle!(entry: entry, response: { "id" => "preceding-evidence-fictional",
      "usage" => { "cost_in_usd_ticks" => 100_000, "input_tokens" => 100, "output_tokens" => 50 } },
      result: { "binding" => prior.fetch(:binding), "outcome" => "preview", "proposal" => result })
    Extraction.stub(:enabled?, false) do
      Net::HTTP.stub(:start, ->(*) { flunk "Predecessor recovery cannot call provider" }) do
        assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ProfessionalDiscoveryRevision.count"] do
          assert_equal "recoverable", @service.attempt_state(**extraction_args)
          assert_equal original_preview, @service.recover!(**extraction_args)
        end
      end
    end
  end

  test "skill limits keep all saved constraints and note rather than inventing unrestricted work" do
    extraction_args, criterion = ready_skill_example(field: "limits",
      options: ["One studio subject", "No event coverage", "Outdoor portraits"], selected: %w[O-1 O-2],
      note: "Only with studio access", multiple: true)
    value = "One studio subject; No event coverage; Only with studio access"
    basis = @discovery.adaptive_extraction_basis!(**extraction_args)
    current = @service.send(:prepare_basis, basis)
    prior = @service.send(:prepare_basis, basis, contract: Extraction::CONTRACT)
    assert_equal Extraction::SKILL_SCOPE_CONTRACT, current.fetch(:binding).fetch("contract")
    refute_equal prior.fetch(:fingerprint), current.fetch(:fingerprint)
    branches = current.fetch(:schema).dig(:properties, :candidates, :items, :anyOf)
    positive = branches.find { |branch| branch.dig(:properties, :proposed_state, :enum) == ["confirmed"] }
    assert_equal [value], positive.dig(:properties, :value, :enum)
    assert_equal ["Q-3"], positive.dig(:properties, :source_ids, :items, :enum)
    assert_equal({ type: "null" }, positive.dig(:properties, :reason))
    refute branches.any? { |branch| branch.dig(:properties, :proposed_state, :enum).include?("excluded") }

    claim = { "criterion_id" => criterion, "proposed_state" => "confirmed",
      "value" => value, "reason" => nil, "source_ids" => ["Q-3"] }
    result = { "candidates" => [claim], "entities" => [] }
    [
      claim.merge("value" => "No restrictions"),
      claim.merge("value" => "One studio subject"),
      claim.merge("value" => value + "; Outdoor portraits"),
      claim.merge("reason" => "All work is possible"),
      claim.merge("source_ids" => ["Q-1"]),
      claim.merge("proposed_state" => "excluded", "value" => nil, "reason" => "No restrictions")
    ].each do |bad|
      assert_raises(GuidedDiscovery::AdaptiveEvidenceContext::Invalid) do
        @service.send(:validate!, current, source_complete(result.merge("candidates" => [bad]), current))
      end
    end
    requests = []
    preview = nil
    mock_provider(result, requests) { preview = @service.extract!(**extraction_args, paid_consent: true) }
    id = preview.fetch("draft").fetch("candidates").sole.fetch("id")
    assert_equal "proposed", preview.dig("projection", "facts").sole.fetch("state")
    applied = @discovery.apply_adaptive_extraction!(**extraction_args, expected_digest: preview.fetch("digest"),
      decisions: disposition_decisions(preview, { id => "accept" }), confirmation: true)
    assert_equal value, applied.payload.dig("reviews", id, "fact", "value")
    assert_equal "confirmed", applied.payload.dig("reviews", id, "fact", "state")
    corrected = @discovery.save_adaptive_answer!(source_digest: @digest, base_revision: applied.version,
      question_id: "Q-3", selected: ["O-3"], note: "")
    quality = @discovery.adaptive_context!(source_digest: @digest, base_revision: corrected.version).dig("projection", "quality")
    assert_equal "stale", quality.fetch("checks").find { |check| check.fetch("id") == criterion }.fetch("status")
    assert_equal value, applied.reload.payload.dig("reviews", id, "fact", "value")
    assert_equal 1, requests.size
    assert_equal 1, @profile.ai_spend_entries.count
  end

  test "recency exact answer blocks invented dates and historical paraphrase remains recoverable" do
    extraction_args, criterion = ready_skill_example(field: "recency",
      options: ["Last practiced during a personal project", "No recent practice"], selected: ["O-1"], note: "Month not remembered")
    basis = @discovery.adaptive_extraction_basis!(**extraction_args)
    current = @service.send(:prepare_basis, basis)
    prior = @service.send(:prepare_basis, basis, contract: Extraction::CONTRACT)
    value = "Last practiced during a personal project; Month not remembered"
    claim = { "criterion_id" => criterion, "proposed_state" => "confirmed",
      "value" => value, "reason" => nil, "source_ids" => ["Q-3"] }
    result = { "candidates" => [claim], "entities" => [] }
    assert_equal value, @service.send(:validate!, current, source_complete(result, current)).dig("draft", "candidates").sole.fetch("value")
    old = result.merge("candidates" => [claim.merge("value" => "Practiced in a personal project")])
    assert_raises(GuidedDiscovery::AdaptiveEvidenceContext::Invalid) { @service.send(:validate!, current, old) }
    assert_raises(GuidedDiscovery::AdaptiveEvidenceContext::Invalid) do
      @service.send(:validate!, current, source_complete(result.merge("candidates" => [claim.merge("value" => "Used in December 2026")]), current))
    end
    original = @service.send(:validate!, prior, old)
    entry, fresh = AiSpendLedger.reserve!(professional_profile: @profile, operation: Extraction::VERSION,
      model: OwnerIntelligence::Grok::MODEL, request_digest: prior.fetch(:fingerprint))
    assert fresh
    AiSpendLedger.settle!(entry: entry, response: { "id" => "preceding-recency-fictional",
      "usage" => { "cost_in_usd_ticks" => 100_000, "input_tokens" => 100, "output_tokens" => 50 } },
      result: { "binding" => prior.fetch(:binding), "outcome" => "preview", "proposal" => old })
    row = @discovery.append_adaptive_round!(source_digest: @digest, base_revision: @row.version,
      proposal: { "questions" => [] })
    changed = extraction_args.merge(base_revision: row.version)
    Extraction.stub(:enabled?, false) do
      Net::HTTP.stub(:start, ->(*) { flunk "Recovery cannot call provider" }) do
        assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ProfessionalDiscoveryRevision.count"] do
          # The exact old revision is immutable, so recovery at current
          # revision must use original paid policy and fresh review binding.
          assert_equal "recoverable_previous", @service.attempt_state(**changed)
          recovered = @service.recover!(**changed)
          assert_equal original.dig("draft", "candidates").sole.fetch("value"),
            recovered.dig("draft", "candidates").sole.fetch("value")
          assert_equal entry.request_digest, recovered.dig("recovered_from", "request_digest")
          assert_equal row.digest, recovered.dig("draft", "revision_digest")
        end
      end
    end
  end

  test "skill scope schema binds each exact answer and leaves unresolved sources without positive branches" do
    criterion = "hard_skills:skill:E-rails:limits"
    rows = [
      { "criterion_id" => criterion, "field" => "limits", "answer" => {
        "id" => "Q-8", "disposition" => "selected", "selected_labels" => ["Read-only access"], "note" => "No production writes" } },
      { "criterion_id" => criterion, "field" => "limits", "answer" => {
        "id" => "Q-9", "disposition" => "custom", "selected_labels" => [], "note" => "Only with code review" } },
      { "criterion_id" => criterion, "field" => "limits", "answer" => {
        "id" => "Q-10", "disposition" => "conditional", "selected_labels" => ["Production access"], "note" => "Pending approval" } }
    ]
    schema = @service.send(:typed_schema_for, rows, exact_skill_scope: true)
    positives = schema.dig(:properties, :candidates, :items, :anyOf).select do |branch|
      branch.dig(:properties, :proposed_state, :enum) == ["confirmed"]
    end
    assert_equal({ "Q-8" => ["Read-only access; No production writes"], "Q-9" => ["Only with code review"] },
      positives.to_h { |branch| [branch.dig(:properties, :source_ids, :items, :enum).sole, branch.dig(:properties, :value, :enum)] })
    refute positives.any? { |branch| branch.dig(:properties, :source_ids, :items, :enum).include?("Q-10") }
  end

  test "canonical autonomy selection is exact and an excluded skill cannot become deliverable" do
    labels = GuidedDiscovery::QuestionAutonomyPolicy.options("en").map { |option| option.fetch("label") }
    extraction_args, criterion = ready_skill_example(field: "autonomy", options: labels, selected: ["O-5"])
    basis = @discovery.adaptive_extraction_basis!(**extraction_args)
    current = @service.send(:prepare_basis, basis)
    prior = @service.send(:prepare_basis, basis, contract: Extraction::CONTRACT)
    assert_equal Extraction::SKILL_AUTONOMY_CONTRACT, current.fetch(:binding).fetch("contract")
    refute_equal prior.fetch(:fingerprint), current.fetch(:fingerprint)
    branches = current.fetch(:schema).dig(:properties, :candidates, :items, :anyOf)
    positive = branches.find { |branch| branch.dig(:properties, :proposed_state, :enum) == ["confirmed"] }
    assert_equal ["excluded"], positive.dig(:properties, :value, :enum)
    assert_equal ["Q-3"], positive.dig(:properties, :source_ids, :items, :enum)
    claim = { "criterion_id" => criterion, "proposed_state" => "confirmed",
      "value" => "excluded", "reason" => nil, "source_ids" => ["Q-3"] }
    result = { "candidates" => [claim], "entities" => [] }
    %w[independent ai_assisted supervised evaluate_first].each do |mode|
      assert_raises(GuidedDiscovery::AdaptiveEvidenceContext::Invalid) do
        @service.send(:validate!, current, source_complete(result.merge("candidates" => [claim.merge("value" => mode)]), current))
      end
    end
    assert_raises(GuidedDiscovery::AdaptiveEvidenceContext::Invalid) do
      @service.send(:validate!, current, source_complete(result.merge("candidates" => [claim.merge("source_ids" => ["Q-2"])]), current))
    end
    assert_raises(GuidedDiscovery::AdaptiveEvidenceContext::Invalid) do
      @service.send(:validate!, current, source_complete(result.merge("candidates" => [claim.merge("reason" => "Actually independent")]), current))
    end
    requests = []
    preview = nil
    mock_provider(result, requests) { preview = @service.extract!(**extraction_args, paid_consent: true) }
    id = preview.fetch("draft").fetch("candidates").sole.fetch("id")
    assert_equal "proposed", preview.dig("projection", "facts").sole.fetch("state")
    applied = @discovery.apply_adaptive_extraction!(**extraction_args, expected_digest: preview.fetch("digest"),
      decisions: disposition_decisions(preview, { id => "accept" }), confirmation: true)
    assert_equal "excluded", applied.payload.dig("reviews", id, "fact", "value")
    assortment = @discovery.adaptive_assortment!(source_digest: @digest, base_revision: applied.version)
    assert_equal "excluded", assortment.fetch("skills").sole.fetch("mode")
    refute assortment.fetch("publication_allowed")
    corrected = @discovery.save_adaptive_answer!(source_digest: @digest, base_revision: applied.version,
      question_id: "Q-3", selected: ["O-2"], note: "")
    quality = @discovery.adaptive_context!(source_digest: @digest, base_revision: corrected.version).dig("projection", "quality")
    assert_equal "stale", quality.fetch("checks").find { |check| check.fetch("id") == criterion }.fetch("status")
    assert_equal "excluded", applied.reload.payload.dig("reviews", id, "fact", "value")
    assert_equal 1, requests.size
    assert_equal 1, @profile.ai_spend_entries.count
  end

  test "canonical autonomy with a qualifying note cannot assert an unconditional mode or rebill invalid result" do
    labels = GuidedDiscovery::QuestionAutonomyPolicy.options("en").map { |option| option.fetch("label") }
    extraction_args, criterion = ready_skill_example(field: "autonomy", options: labels,
      selected: ["O-1"], note: "Only with specialist review")
    current = @service.send(:prepare_basis, @discovery.adaptive_extraction_basis!(**extraction_args))
    assert_equal Extraction::SKILL_AUTONOMY_CONTRACT, current.fetch(:binding).fetch("contract")
    branches = current.fetch(:schema).dig(:properties, :candidates, :items, :anyOf)
    refute branches.any? { |branch| branch.dig(:properties, :proposed_state, :enum).include?("confirmed") }
    claim = { "criterion_id" => criterion, "proposed_state" => "confirmed",
      "value" => "independent", "reason" => nil, "source_ids" => ["Q-3"] }
    result = { "candidates" => [claim], "entities" => [] }
    unknown = result.merge("candidates" => [claim.merge("proposed_state" => "unknown", "value" => nil)])
    assert_equal "unknown", @service.send(:validate!, current, source_complete(unknown, current)).dig("draft", "candidates").sole.fetch("proposed_state")
    requests = []
    mock_provider(result, requests) do
      assert_no_difference "ProfessionalDiscoveryRevision.count" do
        2.times { assert_raises(Extraction::Unavailable) { @service.extract!(**extraction_args, paid_consent: true) } }
        assert_equal "invalid_result", @service.attempt_state(**extraction_args)
      end
    end
    assert_equal 1, requests.size
    assert_equal "invalid_result", @profile.ai_spend_entries.sole.result.fetch("outcome")
    assert_equal "typed_predicate", @profile.ai_spend_entries.sole.result.fetch("reason_code")
  end

  test "canonical autonomy mapping is source specific in all locales and does not classify legacy cards" do
    criterion = "hard_skills:skill:E-rails:autonomy"
    %w[en ru hy es].each do |locale|
      options = GuidedDiscovery::QuestionAutonomyPolicy.options(locale)
      labels = options.map { |option| option.fetch("label") }
      cards = options.each_index.map do |index|
        { "id" => "Q-#{index}", "criterion_id" => criterion, "multiple" => false,
          "options" => labels.map { |label| { "label" => label } } }
      end
      rows = options.each_with_index.map do |option, index|
        { "criterion_id" => criterion, "field" => "autonomy", "answer" => {
          "id" => "Q-#{index}", "disposition" => "selected", "selected_labels" => [option.fetch("label")], "note" => "" } }
      end
      plan = { "locale" => locale, "questions" => cards }
      modes = @service.send(:exact_autonomy_modes, plan, rows)
      assert_equal options.each_with_index.to_h { |option, index| ["Q-#{index}", option.fetch("mode")] }, modes
      schema = @service.send(:typed_schema_for, rows, autonomy_modes: modes)
      positive = schema.dig(:properties, :candidates, :items, :anyOf).select do |branch|
        branch.dig(:properties, :proposed_state, :enum) == ["confirmed"]
      end
      assert_equal modes, positive.to_h { |branch| [branch.dig(:properties, :source_ids, :items, :enum).sole,
        branch.dig(:properties, :value, :enum).sole] }
      rows.first["answer"]["disposition"] = "conditional"
      rows[1]["answer"]["note"] = "Needs clarification"
      cards.last["options"] = [{ "label" => "Legacy free text" }]
      modes = @service.send(:exact_autonomy_modes, plan, rows)
      assert_nil modes.fetch("Q-0")
      assert_nil modes.fetch("Q-1")
      refute modes.key?("Q-4")
      schema = @service.send(:typed_schema_for, rows, autonomy_modes: modes)
      positives = schema.dig(:properties, :candidates, :items, :anyOf).select do |branch|
        branch.dig(:properties, :proposed_state, :enum) == ["confirmed"]
      end
      assert_equal %w[Q-2 Q-3], positives.map { |branch| branch.dig(:properties, :source_ids, :items, :enum).sole }
    end
  end

  test "settled predecessor autonomy extraction keeps exact original contract and is free to recover" do
    labels = GuidedDiscovery::QuestionAutonomyPolicy.options("en").map { |option| option.fetch("label") }
    extraction_args, criterion = ready_skill_example(field: "autonomy", options: labels, selected: ["O-2"])
    basis = @discovery.adaptive_extraction_basis!(**extraction_args)
    prior = @service.send(:prepare_basis, basis, contract: Extraction::CONTRACT)
    claim = { "criterion_id" => criterion, "proposed_state" => "confirmed",
      "value" => "ai_assisted", "reason" => nil, "source_ids" => ["Q-3"] }
    result = { "candidates" => [claim], "entities" => [] }
    original = @service.send(:validate!, prior, result)
    entry, fresh = AiSpendLedger.reserve!(professional_profile: @profile, operation: Extraction::VERSION,
      model: OwnerIntelligence::Grok::MODEL, request_digest: prior.fetch(:fingerprint))
    assert fresh
    AiSpendLedger.settle!(entry: entry, response: { "id" => "preceding-autonomy-fictional",
      "usage" => { "cost_in_usd_ticks" => 100_000, "input_tokens" => 100, "output_tokens" => 50 } },
      result: { "binding" => prior.fetch(:binding), "outcome" => "preview", "proposal" => result })
    Extraction.stub(:enabled?, false) do
      Net::HTTP.stub(:start, ->(*) { flunk "Recovery cannot call provider" }) do
        assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ProfessionalDiscoveryRevision.count"] do
          assert_equal "recoverable", @service.attempt_state(**extraction_args)
          assert_equal original, @service.recover!(**extraction_args)
        end
      end
    end
  end

  test "canonical willingness cannot turn unwillingness into a commercial offer" do
    labels = GuidedDiscovery::QuestionWillingnessPolicy.options("en").map { |option| option.fetch("label") }
    extraction_args, criterion = ready_skill_example(field: "willingness", options: labels, selected: ["O-4"])
    basis = @discovery.adaptive_extraction_basis!(**extraction_args)
    current = @service.send(:prepare_basis, basis)
    assert_equal Extraction::SKILL_WILLINGNESS_CONTRACT, current.fetch(:binding).fetch("contract")
    branches = current.fetch(:schema).dig(:properties, :candidates, :items, :anyOf)
    positive = branches.find { |branch| branch.dig(:properties, :proposed_state, :enum) == ["confirmed"] }
    assert_equal ["not_interested"], positive.dig(:properties, :value, :enum)
    assert_equal ["Q-3"], positive.dig(:properties, :source_ids, :items, :enum)
    claim = { "criterion_id" => criterion, "proposed_state" => "confirmed",
      "value" => "not_interested", "reason" => nil, "source_ids" => ["Q-3"] }
    result = { "candidates" => [claim], "entities" => [] }
    %w[actively_offer consider only_if_simple].each do |mode|
      assert_raises(GuidedDiscovery::AdaptiveEvidenceContext::Invalid) do
        @service.send(:validate!, current, source_complete(result.merge("candidates" => [claim.merge("value" => mode)]), current))
      end
    end
    assert_raises(GuidedDiscovery::AdaptiveEvidenceContext::Invalid) do
      @service.send(:validate!, current, source_complete(result.merge("candidates" => [claim.merge("proposed_state" => "excluded", "value" => nil, "reason" => "Invented reason")]), current))
    end
    requests = []
    preview = nil
    mock_provider(result, requests) { preview = @service.extract!(**extraction_args, paid_consent: true) }
    id = preview.fetch("draft").fetch("candidates").sole.fetch("id")
    assert_equal "proposed", preview.dig("projection", "facts").sole.fetch("state")
    applied = @discovery.apply_adaptive_extraction!(**extraction_args, expected_digest: preview.fetch("digest"),
      decisions: disposition_decisions(preview, { id => "accept" }), confirmation: true)
    assert_equal "not_interested", applied.payload.dig("reviews", id, "fact", "value")
    assortment = @discovery.adaptive_assortment!(source_digest: @digest, base_revision: applied.version)
    assert_equal "excluded", assortment.fetch("skills").sole.fetch("mode")
    refute assortment.fetch("publication_allowed")
    corrected = @discovery.save_adaptive_answer!(source_digest: @digest, base_revision: applied.version,
      question_id: "Q-3", selected: ["O-3"], note: "")
    quality = @discovery.adaptive_context!(source_digest: @digest, base_revision: corrected.version).dig("projection", "quality")
    assert_equal "stale", quality.fetch("checks").find { |check| check.fetch("id") == criterion }.fetch("status")
    assert_equal "not_interested", applied.reload.payload.dig("reviews", id, "fact", "value")
    updated_args = extraction_args.merge(base_revision: corrected.version)
    updated = @service.send(:prepare_basis, @discovery.adaptive_extraction_basis!(**updated_args))
    new_claim = claim.merge("value" => "only_if_simple")
    assert_equal "only_if_simple", @service.send(:validate!, updated, source_complete(result.merge("candidates" => [new_claim]), updated)).dig("draft", "candidates").sole.fetch("value")
    assert_raises(GuidedDiscovery::AdaptiveEvidenceContext::Invalid) do
      @service.send(:validate!, updated, source_complete(result.merge("candidates" => [claim.merge("value" => "actively_offer")]), updated))
    end
    assert_equal 1, requests.size
  end

  test "willingness and autonomy source enums stay independent in all four locales" do
    %w[en ru hy es].each do |locale|
      policies = { "autonomy" => GuidedDiscovery::QuestionAutonomyPolicy, "willingness" => GuidedDiscovery::QuestionWillingnessPolicy }
      rows = []
      cards = []
      expected = {}
      policies.each do |field, policy|
        options = policy.options(locale)
        criterion = "hard_skills:skill:E-photo:#{field}"
        options.each_with_index do |option, index|
          id = "#{field}-#{index}"
          cards << { "id" => id, "criterion_id" => criterion, "multiple" => false,
            "options" => options.map { |item| { "label" => item.fetch("label") } } }
          rows << { "criterion_id" => criterion, "field" => field, "answer" => {
            "id" => id, "disposition" => "selected", "selected_labels" => [option.fetch("label")], "note" => "" } }
          expected[id] = option.fetch("mode")
        end
      end
      plan = { "locale" => locale, "questions" => cards }
      actual = @service.send(:exact_autonomy_modes, plan, rows).merge(@service.send(:exact_willingness_modes, plan, rows))
      assert_equal expected, actual
      rows.find { |row| row.dig("answer", "id") == "willingness-0" }.fetch("answer")["note"] = "Only if a third party approves"
      rows.find { |row| row.dig("answer", "id") == "willingness-1" }.fetch("answer")["disposition"] = "conditional"
      actual = @service.send(:exact_autonomy_modes, plan, rows).merge(@service.send(:exact_willingness_modes, plan, rows))
      assert_nil actual.fetch("willingness-0")
      assert_nil actual.fetch("willingness-1")
      schema = @service.send(:typed_schema_for, rows, autonomy_modes: actual)
      positives = schema.dig(:properties, :candidates, :items, :anyOf).select do |branch|
        branch.dig(:properties, :proposed_state, :enum) == ["confirmed"]
      end
      assert_equal actual.compact, positives.to_h { |branch| [branch.dig(:properties, :source_ids, :items, :enum).sole,
        branch.dig(:properties, :value, :enum).sole] }
    end
  end

  test "historical paid willingness result is recoverable without a new charge" do
    labels = GuidedDiscovery::QuestionWillingnessPolicy.options("en").map { |option| option.fetch("label") }
    extraction_args, criterion = ready_skill_example(field: "willingness", options: labels, selected: ["O-3"])
    basis = @discovery.adaptive_extraction_basis!(**extraction_args)
    prior = @service.send(:prepare_basis, basis, contract: Extraction::CONTRACT)
    current = @service.send(:prepare_basis, basis)
    refute_equal prior.fetch(:fingerprint), current.fetch(:fingerprint)
    claim = { "criterion_id" => criterion, "proposed_state" => "confirmed",
      "value" => "only_if_simple", "reason" => nil, "source_ids" => ["Q-3"] }
    result = { "candidates" => [claim], "entities" => [] }
    original = @service.send(:validate!, prior, result)
    entry, fresh = AiSpendLedger.reserve!(professional_profile: @profile, operation: Extraction::VERSION,
      model: OwnerIntelligence::Grok::MODEL, request_digest: prior.fetch(:fingerprint))
    assert fresh
    AiSpendLedger.settle!(entry: entry, response: { "id" => "willingness-extract-predecessor-fictional",
      "usage" => { "cost_in_usd_ticks" => 100_000, "input_tokens" => 100, "output_tokens" => 50 } },
      result: { "binding" => prior.fetch(:binding), "outcome" => "preview", "proposal" => result })
    Extraction.stub(:enabled?, false) do
      Net::HTTP.stub(:start, ->(*) { flunk "Recovery cannot call provider" }) do
        assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ProfessionalDiscoveryRevision.count"] do
          assert_equal "recoverable", @service.attempt_state(**extraction_args)
          assert_equal original, @service.recover!(**extraction_args)
        end
      end
    end
  end

  test "foreign owner cannot recover another profile extraction" do
    assert_raises(ActiveRecord::RecordNotFound) do
      Extraction.new(owner: make_test_owner("foreign-extraction@example.test"), profile: @profile)
    end
  end

  test "settled entity extraction applies exact explicit decisions once without payment or inventory credit" do
    requests = []
    preview = nil
    mock_provider(proposal, requests) { preview = @service.extract!(**args, paid_consent: true) }
    id = preview.fetch("entity_proposals").sole.fetch("id")
    review_args = args.merge(expected_digest: preview.fetch("digest"), decisions: disposition_decisions(preview, { id => "accept" }), confirmation: true)
    Extraction.stub(:enabled?, false) do
      Net::HTTP.stub(:start, ->(*) { flunk "Review must not call provider" }) do
        assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ProfessionalContextSnapshot.count", "ServiceOffering.count"] do
          assert_no_difference "ProfessionalDiscoveryRevision.count" do
            assert_raises(Discovery::Invalid) { @discovery.apply_adaptive_extraction!(**review_args.merge(confirmation: false)) }
            assert_raises(Discovery::Invalid) { @discovery.apply_adaptive_extraction!(**review_args.merge(decisions: {})) }
            assert_raises(Discovery::Invalid) { @discovery.apply_adaptive_extraction!(**review_args.merge(decisions: { "forged" => "accept" })) }
            assert_raises(Discovery::Conflict) { @discovery.apply_adaptive_extraction!(**review_args.merge(expected_digest: "f" * 64)) }
          end
          assert_difference "ProfessionalDiscoveryRevision.count", 1 do
            row = @discovery.apply_adaptive_extraction!(**review_args)
            entity = row.payload.fetch("entities").sole
            assert_equal "Photographer", entity.fetch("label")
            assert_equal "profession", entity.fetch("kind")
            assert_equal "Q-1", entity.fetch("source_refs").sole.fetch("id")
            record = row.payload.fetch("extraction_reviews").fetch(preview.fetch("packet_digest"))
            assert_equal @owner.id, record.fetch("actor_id")
            assert_equal @row.digest, record.fetch("revision_digest")
            assert_equal review_args.fetch(:decisions), record.fetch("decisions")
            assert_equal row.id, @discovery.apply_adaptive_extraction!(**review_args).id
            state = @discovery.adaptive_context!(source_digest: @digest, base_revision: row.version)
            assert_equal 0.0, state.dig("projection", "quality", "quality_percent")
            assert_raises(Discovery::Conflict) { @discovery.apply_adaptive_extraction!(**review_args.merge(decisions: disposition_decisions(preview, { id => "reject" }))) }
          end
        end
      end
    end
    assert_equal 1, requests.size
    assert_empty @row.reload.payload.fetch("entities")
    assert_equal "draft", @profile.reload.onboarding_state
  end

  test "reviewed answer cannot incur a new extraction across unrelated revisions or overlapping batches" do
    requests = []
    preview = nil
    mock_provider(proposal, requests) { preview = @service.extract!(**args, paid_consent: true) }
    id = preview.fetch("entity_proposals").sole.fetch("id")
    row = @discovery.apply_adaptive_extraction!(**args, expected_digest: preview.fetch("digest"),
      decisions: disposition_decisions(preview, { id => "accept" }), confirmation: true)
    original_ref = row.payload.dig("extraction_reviews", preview.fetch("packet_digest"), "answer_refs").sole
    reviewed_args = args.merge(base_revision: row.version)
    mock_provider(proposal, requests) do
      assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ProfessionalDiscoveryRevision.count"] do
        assert_equal "reviewed", @service.attempt_state(**reviewed_args)
        assert_raises(Extraction::Unavailable) { @service.extract!(**reviewed_args, paid_consent: true) }
      end
    end

    packet = @discovery.adaptive_provider_context!(source_digest: @digest, base_revision: row.version)
    target = JSON.parse(packet.fetch("input")).fetch("targets").find { |item| item["criterion_id"] != "identity:professions" }
    row = @discovery.append_adaptive_round!(source_digest: @digest, base_revision: row.version,
      proposal: { "questions" => [{ "criterion_id" => target.fetch("criterion_id"), "attempt_key" => target.fetch("attempt_key"),
        "text" => "What professional evidence is available?", "multiple" => false, "options" => ["Available", "Not available"], "source_ids" => [] }] })
    row = @discovery.save_adaptive_answer!(source_digest: @digest, base_revision: row.version,
      question_id: "Q-2", selected: ["O-1"], note: "")
    current_args = args.merge(base_revision: row.version)
    current_sources = @discovery.evidence_context!(source_digest: @digest, base_revision: row.version).fetch("answer_sources")
    assert_equal original_ref.fetch("digest"), current_sources.find { |source| source["id"] == "Q-1" }.fetch("digest")
    mixed_args = current_args.merge(question_ids: ["Q-2", "Q-1"])
    mock_provider({ "candidates" => [], "entities" => [] }, requests) do
      assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ProfessionalDiscoveryRevision.count"] do
        assert_equal "reviewed", @service.attempt_state(**current_args)
        assert_equal "reviewed_overlap", @service.attempt_state(**mixed_args)
        assert_raises(Extraction::Unavailable) { @service.extract!(**mixed_args, paid_consent: true) }
        assert_equal "reviewed_overlap", @service.attempt_state(**mixed_args.merge(question_ids: ["Q-1", "Q-2"]))
      end
      fresh_args = current_args.merge(question_ids: ["Q-2"])
      assert_equal "available", @service.attempt_state(**fresh_args)
      assert_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"], 1 do
        @service.extract!(**fresh_args, paid_consent: true)
      end
    end
    assert_equal 2, requests.size
    assert_equal original_ref, row.payload.dig("extraction_reviews", preview.fetch("packet_digest"), "answer_refs").sole
  end

  test "mixed settled extraction persists explicit facts and identities and only corrected evidence becomes stale" do
    packet = @discovery.adaptive_provider_context!(source_digest: @digest, base_revision: @row.version)
    target = JSON.parse(packet.fetch("input")).fetch("targets").find { |item| item["criterion_id"] == "client_fit:exclusions" }
    assert target, "Expected client-fit exclusion gap"
    row = @discovery.append_adaptive_round!(source_digest: @digest, base_revision: @row.version,
      proposal: { "questions" => [{ "criterion_id" => target.fetch("criterion_id"), "attempt_key" => target.fetch("attempt_key"),
        "text" => "Which projects are outside your portrait photography scope?", "multiple" => false,
        "options" => ["Wedding events excluded", "Wedding events considered"], "source_ids" => [] }] })
    @row = @discovery.save_adaptive_answer!(source_digest: @digest, base_revision: row.version,
      question_id: "Q-2", selected: ["O-1"], note: "")
    mixed_args = args.merge(question_ids: ["Q-1", "Q-2"])
    mixed = proposal.merge("candidates" => [
      { "criterion_id" => "client_fit:exclusions", "proposed_state" => "confirmed",
        "value" => "Wedding events excluded", "reason" => nil, "source_ids" => ["Q-2"] },
      { "criterion_id" => "client_fit:exclusions", "proposed_state" => "unknown",
        "value" => nil, "reason" => nil, "source_ids" => ["Q-2"] }
    ])
    requests = []
    preview = nil
    mock_provider(mixed, requests) do
      assert_no_difference ["ProfessionalDiscoveryRevision.count", "ProfessionalContextSnapshot.count", "ServiceOffering.count"] do
        assert_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"], 1 do
          preview = @service.extract!(**mixed_args, paid_consent: true)
        end
      end
    end
    assert_empty @row.reload.payload.fetch("entities")
    assert_empty @row.payload.fetch("reviews")
    fact_candidates = preview.fetch("draft").fetch("candidates")
    accepted = fact_candidates.find { |candidate| candidate["proposed_state"] == "confirmed" }.fetch("id")
    rejected = fact_candidates.find { |candidate| candidate["proposed_state"] == "unknown" }.fetch("id")
    entity_id = preview.fetch("entity_proposals").sole.fetch("id")
    decisions = disposition_decisions(preview, { accepted => "accept", rejected => "reject", entity_id => "accept" })
    review_args = mixed_args.merge(expected_digest: preview.fetch("digest"), decisions: decisions, confirmation: true)
    applied = nil
    Extraction.stub(:enabled?, false) do
      Net::HTTP.stub(:start, ->(*) { flunk "Review must not call provider" }) do
        assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ProfessionalContextSnapshot.count", "ServiceOffering.count"] do
          assert_no_difference "ProfessionalDiscoveryRevision.count" do
            assert_raises(Discovery::Invalid) do
              @discovery.apply_adaptive_extraction!(**review_args.merge(decisions: decisions.except(rejected)))
            end
          end
          assert_difference "ProfessionalDiscoveryRevision.count", 1 do
            applied = @discovery.apply_adaptive_extraction!(**review_args)
            assert_equal applied.id, @discovery.apply_adaptive_extraction!(**review_args).id
          end
        end
      end
    end
    reviews = applied.payload.fetch("reviews")
    assert_equal "accept", reviews.fetch(accepted).fetch("decision")
    assert_equal "reject", reviews.fetch(rejected).fetch("decision")
    assert_nil reviews.fetch(rejected).fetch("fact")
    fact = reviews.fetch(accepted).fetch("fact")
    assert_equal "confirmed", fact.fetch("state")
    assert_equal "Wedding events excluded", fact.fetch("value")
    assert_includes fact.fetch("source_refs").map { |ref| ref.fetch("id") }, "Q-2"
    assert_equal "owner_review", reviews.fetch(accepted).fetch("review_sources").values.sole.fetch("kind")
    assert_equal "Photographer", applied.payload.fetch("entities").sole.fetch("label")
    state = @discovery.adaptive_context!(source_digest: @digest, base_revision: applied.version)
    checks = state.dig("projection", "quality", "checks").index_by { |check| check.fetch("id") }
    assert_equal "satisfied", checks.fetch("client_fit:exclusions").fetch("status")
    assert_equal "missing", checks.fetch("identity:professions").fetch("status")
    refute state.dig("projection", "quality", "data_complete")

    corrected = @discovery.save_adaptive_answer!(source_digest: @digest, base_revision: applied.version,
      question_id: "Q-2", selected: ["O-2"], note: "")
    current = @discovery.adaptive_context!(source_digest: @digest, base_revision: corrected.version)
    check = current.dig("projection", "quality", "checks").find { |item| item["id"] == "client_fit:exclusions" }
    assert_equal "stale", check.fetch("status")
    assert_equal "confirmed", applied.reload.payload.dig("reviews", accepted, "fact", "state")
    assert_equal "Photographer", corrected.payload.fetch("entities").sole.fetch("label")
    Extraction.stub(:enabled?, true) do
      assert_equal "reviewed", @service.attempt_state(**args.merge(base_revision: corrected.version))
      assert_equal "available", @service.attempt_state(**args.merge(base_revision: corrected.version, question_ids: ["Q-2"]))
    end
    assert_equal 1, requests.size
    assert_equal 100_000, @profile.ai_spend_entries.sole.charged_ticks
    assert_equal "draft", @profile.reload.onboarding_state
  end

  test "reject all and acknowledge empty extraction preserve explicit history without new facts" do
    requests = []
    preview = nil
    mock_provider(proposal, requests) { preview = @service.extract!(**args, paid_consent: true) }
    id = preview.fetch("entity_proposals").sole.fetch("id")
    row = @discovery.apply_adaptive_extraction!(**args, expected_digest: preview.fetch("digest"),
      decisions: disposition_decisions(preview, { id => "reject" }), confirmation: true)
    assert_empty row.payload.fetch("entities")
    assert_equal "reject", row.payload.dig("extraction_reviews", preview.fetch("packet_digest"), "decisions", id)
    mock_provider(proposal, requests) do
      assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"] do
        assert_equal "reviewed", @service.attempt_state(**args.merge(base_revision: row.version))
        assert_raises(Extraction::Unavailable) do
          @service.extract!(**args.merge(base_revision: row.version), paid_consent: true)
        end
      end
    end
    # Use a changed answer for the next extraction, not a repeat of the same input.
    @row = @discovery.save_adaptive_answer!(source_digest: @digest, base_revision: row.version,
      question_id: "Q-1", selected: ["O-2"], note: "")
    mock_provider({ "candidates" => [], "entities" => [] }, requests) { preview = @service.extract!(**args, paid_consent: true) }
    row = @discovery.apply_adaptive_extraction!(**args, expected_digest: preview.fetch("digest"),
      decisions: disposition_decisions(preview), confirmation: true)
    assert_empty row.payload.fetch("entities")
    assert_equal ["accept"], row.payload.dig("extraction_reviews", preview.fetch("packet_digest"), "decisions").values.uniq
    assert_equal 2, row.payload.fetch("extraction_reviews").size
    mock_provider(proposal, requests) do
      assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"] do
        assert_equal "reviewed", @service.attempt_state(**args.merge(base_revision: row.version))
        assert_raises(Extraction::Unavailable) do
          @service.extract!(**args.merge(base_revision: row.version), paid_consent: true)
        end
      end
    end
    assert_equal 2, requests.size
  end

  test "review of corrected answer is stale and cannot apply settled proposals" do
    preview = nil
    mock_provider(proposal, []) { preview = @service.extract!(**args, paid_consent: true) }
    old_args = args
    id = preview.fetch("entity_proposals").sole.fetch("id")
    changed = @discovery.save_adaptive_answer!(source_digest: @digest, base_revision: @row.version,
      question_id: "Q-1", selected: ["O-2"], note: "")
    assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count"] do
      assert_raises(Discovery::Conflict) do
        @discovery.apply_adaptive_extraction!(**old_args, expected_digest: preview.fetch("digest"),
          decisions: disposition_decisions(preview, { id => "accept" }), confirmation: true)
      end
      assert_raises(Discovery::Invalid) do
        @discovery.apply_adaptive_extraction!(**old_args.merge(base_revision: changed.version), expected_digest: preview.fetch("digest"),
          decisions: disposition_decisions(preview, { id => "accept" }), confirmation: true)
      end
    end
    assert_empty @discovery.read.dig("plan", "entities")
  end

  test "owner confirms only full current inventory and supersedes earlier inventory without new spend" do
    preview = nil
    mock_provider(proposal, []) { preview = @service.extract!(**args, paid_consent: true) }
    id = preview.fetch("entity_proposals").sole.fetch("id")
    row = @discovery.apply_adaptive_extraction!(**args, expected_digest: preview.fetch("digest"),
      decisions: disposition_decisions(preview, { id => "accept" }), confirmation: true)
    entity_id = row.payload.fetch("entities").sole.fetch("id")
    inventory_args = { source_digest: @digest, base_revision: row.version, kind: "profession",
      entity_ids: [entity_id], question_ids: ["Q-1"] }
    draft = @discovery.preview_adaptive_inventory!(**inventory_args)
    confirm = inventory_args.merge(expected_digest: draft.fetch("digest"), confirmation: true)
    assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ProfessionalContextSnapshot.count", "ServiceOffering.count"] do
      assert_no_difference "ProfessionalDiscoveryRevision.count" do
        assert_raises(Discovery::Invalid) { @discovery.confirm_adaptive_inventory!(**confirm.merge(confirmation: false)) }
        assert_raises(Discovery::Invalid) { @discovery.confirm_adaptive_inventory!(**confirm.merge(entity_ids: [])) }
        assert_raises(Discovery::Invalid) { @discovery.preview_adaptive_inventory!(**inventory_args.merge(entity_ids: ["foreign"])) }
        assert_raises(Discovery::Invalid) { @discovery.preview_adaptive_inventory!(**inventory_args.merge(question_ids: ["Q-999"])) }
        assert_raises(Discovery::Conflict) { @discovery.confirm_adaptive_inventory!(**confirm.merge(expected_digest: "f" * 64)) }
      end
      assert_difference "ProfessionalDiscoveryRevision.count", 1 do
        row = @discovery.confirm_adaptive_inventory!(**confirm)
        assert_equal row.id, @discovery.confirm_adaptive_inventory!(**confirm).id
      end
      state = @discovery.adaptive_context!(source_digest: @digest, base_revision: row.version)
      assert_equal "satisfied", state.dig("projection", "quality", "checks").find { |check| check["id"] == "identity:professions" }.fetch("status")
      refute state.dig("projection", "quality", "data_complete")
      old = row
      row = @discovery.save_adaptive_answer!(source_digest: @digest, base_revision: row.version,
        question_id: "Q-1", selected: %w[O-1 O-2], note: "Both professions")
      assert_raises(Discovery::Invalid) do
        @discovery.preview_adaptive_inventory!(**inventory_args.merge(base_revision: row.version))
      end
      row = @discovery.register_adaptive_entities!(source_digest: @digest, base_revision: row.version,
        declarations: [{ "kind" => "profession", "label" => "Photographer", "source_ids" => ["Q-1"] },
          { "kind" => "profession", "label" => "Tailor", "source_ids" => ["Q-1"] }], confirmation: true)
      ids = row.payload.fetch("entities").map { |entity| entity.fetch("id") }
      inventory_args = inventory_args.merge(base_revision: row.version, entity_ids: ids)
      assert_raises(Discovery::Invalid) { @discovery.preview_adaptive_inventory!(**inventory_args.merge(entity_ids: [entity_id])) }
      draft = @discovery.preview_adaptive_inventory!(**inventory_args)
      row = @discovery.confirm_adaptive_inventory!(**inventory_args, expected_digest: draft.fetch("digest"), confirmation: true)
      reviews = row.payload.fetch("reviews").values.select { |review| review.fetch("candidate").fetch("criterion_id") == "identity:professions" }
      assert_equal %w[accept reject], reviews.map { |review| review.fetch("decision") }.sort
      state = @discovery.adaptive_context!(source_digest: @digest, base_revision: row.version)
      assert_equal "satisfied", state.dig("projection", "quality", "checks").find { |check| check["id"] == "identity:professions" }.fetch("status")
      assert_equal ids.sort, reviews.find { |review| review.fetch("decision") == "accept" }.dig("fact", "value")
      assert_equal "accept", old.reload.payload.fetch("reviews").values.sole.fetch("decision")
    end
    assert_equal "draft", @profile.reload.onboarding_state
  end
  test "current extraction binds every answer to a reviewed source disposition" do
    prepared = @service.send(:prepare_basis, @discovery.adaptive_extraction_basis!(**args))
    assert_equal Extraction::SOURCE_DISPOSITION_VERSION, prepared.fetch(:source_disposition_version)
    assert_equal Extraction::SOURCE_DISPOSITION_VERSION, prepared.dig(:binding, "source_disposition_version")
    assert_includes prepared.fetch(:schema).fetch(:required), "source_dispositions"
    assert_equal 1, prepared.dig(:schema, :properties, :source_dispositions, :minItems)

    requests = []
    preview = nil
    mock_provider(proposal, requests) { preview = @service.extract!(**args, paid_consent: true) }
    disposition = preview.fetch("source_dispositions").sole
    assert_equal "Q-1", disposition.dig("source_ref", "id")
    assert_equal "facts_proposed", disposition.fetch("disposition")
    assert_equal "proposed", disposition.fetch("state")

    decisions = disposition_decisions(preview, { preview.fetch("entity_proposals").sole.fetch("id") => "accept" })
    row = @discovery.apply_adaptive_extraction!(**args, expected_digest: preview.fetch("digest"),
      decisions: decisions, confirmation: true)
    record = row.payload.dig("extraction_reviews", preview.fetch("packet_digest"))
    assert_equal "accept", record.fetch("source_dispositions").sole.fetch("decision")
    assert_equal @owner.id, record.fetch("source_dispositions").sole.fetch("actor_id")
    source = @discovery.evidence_context!(source_digest: @digest, base_revision: row.version).fetch("answer_sources").find { |item| item.fetch("id") == "Q-1" }
    assert_equal source.fetch("digest"), record.fetch("source_dispositions").sole.dig("source_ref", "digest")
  end

  test "missing source disposition coverage settles actual cost and blocks retry" do
    requests = []
    mock_provider(proposal, requests, source_dispositions: false) do
      assert_raises(Extraction::Unavailable) { @service.extract!(**args, paid_consent: true) }
      assert_equal "invalid_result", @service.attempt_state(**args)
      assert_raises(Extraction::Unavailable) { @service.extract!(**args, paid_consent: true) }
    end
    assert_equal 1, requests.size
    entry = @profile.ai_spend_entries.sole
    assert_equal "settled", entry.status
    assert_equal 100_000, entry.charged_ticks
    assert_equal "invalid_result", entry.result.fetch("outcome")
    assert_equal "validation_failed", entry.result.fetch("reason_code")
    refute entry.result.key?("proposal")
  end

end
