require "test_helper"
require "tempfile"
require_relative "../../support/owner_service_catalogue_test_data"

class AdaptivePortfolioFaqGenerationTest < ActiveSupport::TestCase
  include OwnerServiceCatalogueTestData
  Generation = OwnerIntelligence::AdaptivePortfolioFaqGeneration
  Discovery = OwnerIntelligence::ProfessionalDiscovery

  setup do
    @owner = make_test_owner("portfolio-faq-generation@example.test")
    @profile = @owner.create_owner_workspace!.create_professional_profile!
    @discovery = Discovery.new(owner: @owner, profile: @profile)
    @digest = @discovery.read.fetch("source_digest")
    @discovery.append_round!(source_digest: @digest, base_revision: 0, locale: "en", proposal: { "questions" => [
      { "text" => "Which professional work?", "multiple" => false, "options" => ["Tailoring", "Photography"], "source_ids" => [] },
      { "text" => "Which channel?", "multiple" => false, "options" => ["Email", "Phone"], "source_ids" => [] }
    ] })
    row = @discovery.save_answer!(source_digest: @digest, base_revision: 1, question_id: "Q-1", selected: ["O-1"], note: "")
    row = @discovery.save_answer!(source_digest: @digest, base_revision: row.version, question_id: "Q-2", selected: ["O-1"], note: "")
    row = @discovery.start_adaptive!(source_digest: @digest, base_revision: row.version, locale: "en", confirmation: true)
    row = @discovery.register_adaptive_entities!(source_digest: @digest, base_revision: row.version, confirmation: true,
      declarations: [{ "kind" => "case", "label" => "PRIVATE_CASE_CANARY", "source_ids" => ["Q-1"] },
        { "kind" => "service", "label" => "PRIVATE_SERVICE_CANARY", "source_ids" => ["Q-1"] }])
    @case = row.payload.fetch("entities").find { |entity| entity.fetch("kind") == "case" }.fetch("id")
    @service_id = row.payload.fetch("entities").find { |entity| entity.fetch("kind") == "service" }.fetch("id")
    @criterion = "services:service:#{@service_id}:pricing"
    @row = review(row, [
      fact("portfolio:case:#{@case}:contribution", "PRIVATE_CONTRIBUTION_CANARY"),
      fact(@criterion, nil, "quote_only", "PRIVATE_PRICE_CANARY"),
      fact("consultation:faq", "PRIVATE_MANUAL_FAQ_CANARY")
    ])
    @service = Generation.new(owner: @owner, profile: @profile)
    @old_key = ENV["XAI_API_KEY"]
    ENV["XAI_API_KEY"] = "xai-synthetic-test-only-no-network-key"
  end

  teardown do
    ENV["XAI_API_KEY"] = @old_key
  end

  def fact(id, value, state = "confirmed", reason = nil)
    { "criterion_id" => id, "proposed_state" => state, "value" => value, "reason" => reason, "source_ids" => ["Q-1"] }
  end

  def review(row, candidates)
    draft = @discovery.preview_evidence!(source_digest: @digest, base_revision: row.version, candidates: candidates).fetch("draft")
    @discovery.save_adaptive_review!(source_digest: @digest, base_revision: row.version, candidates: candidates,
      expected_digest: draft.fetch("digest"), decisions: draft.fetch("candidates").to_h { |candidate| [candidate.fetch("id"), "accept"] }, confirmation: true)
  end

  def args
    { source_digest: @digest, base_revision: @row.version, case_ids: [@case], service_ids: [@service_id], policy_ids: [] }
  end

  def proposal
    { "case_ids" => ["C1"], "faq" => [{ "question" => "How is the price determined?", "service_id" => "S1", "criterion_ids" => ["F1"] }] }
  end

  def mock_provider(result, requests)
    response = Struct.new(:code, :body).new("200", JSON.generate(status: "completed", id: "response-portfolio-faq-fictional",
      output: [{ type: "message", content: [{ type: "output_text", text: JSON.generate(result) }] }],
      usage: { cost_in_usd_ticks: 100_000, input_tokens: 100, output_tokens: 50 }))
    http = Object.new
    http.define_singleton_method(:request) { |req| requests << JSON.parse(req.body); response }
    Generation.stub(:enabled?, true) do
      Net::HTTP.stub(:start, ->(*_args, **_kwargs, &block) { block.call(http) }) { yield }
    end
  end

  test "metadata only one paid operation and free exact recovery attaches canonical facts privately" do
    requests = []
    result = nil
    assert_no_difference ["ProfessionalDiscoveryRevision.count", "ServiceOffering.count", "ProfessionalContextSnapshot.count"] do
      mock_provider(proposal, requests) do
        assert_equal "available", @service.attempt_state(**args)
        assert_raises(Generation::Unavailable) { @service.generate!(**args, paid_consent: "true") }
        assert_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"], 1 do
          result = @service.generate!(**args, paid_consent: true)
          assert_equal result, @service.generate!(**args, paid_consent: true)
        end
      end
      Generation.stub(:enabled?, false) do
        Net::HTTP.stub(:start, ->(*) { flunk "Recovery must not call provider" }) do
          assert_equal "recoverable", @service.attempt_state(**args)
          assert_equal result, @service.recover!(**args)
        end
      end
    end
    assert_equal 1, requests.size
    request = requests.sole
    refute_includes request.to_json, "PRIVATE_"
    refute_includes request.to_json, @case
    refute_includes request.to_json, @service_id
    assert_equal Generation::VERSION, request.dig("text", "format", "name")
    assert_equal false, request.fetch("store")
    assert_equal [], request.fetch("tools")
    assert_equal @case, result.fetch("cases").sole.fetch("case_id")
    assert_equal "evidence_gap", result.fetch("cases").sole.fetch("state")
    assert_equal "PRIVATE_PRICE_CANARY", result.fetch("faq").sole.fetch("answer_facts").sole.fetch("reason")
    assert_equal "PRIVATE_MANUAL_FAQ_CANARY", result.dig("existing_faq", "value")
    refute result.fetch("publication_allowed")
    entry = @profile.ai_spend_entries.sole
    assert_equal Generation::VERSION, entry.operation
    assert_equal "settled", entry.status
    assert_equal 100_000, entry.charged_ticks
    refute_includes entry.result.to_json, "PRIVATE_"
  end

  test "unchanged private content recovers across unrelated revisions without another charge" do
    requests = []
    result = nil
    mock_provider(proposal, requests) { result = @service.generate!(**args, paid_consent: true) }
    row = @discovery.save_adaptive_answer!(source_digest: @digest, base_revision: @row.version,
      question_id: "Q-2", selected: ["O-2"], note: "")
    current = args.merge(base_revision: row.version)
    assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"] do
      recovered = @service.recover!(**current)
      refute_equal result.fetch("digest"), recovered.fetch("digest")
      assert_equal @profile.ai_spend_entries.sole.request_digest, recovered.dig("recovered_from", "request_digest")
    end
    assert_equal 1, requests.size
  end

  test "private source URL edits preserve material portfolio request recovery and don't imply evidence" do
    url = "https://example.com/private-tailoring-source"
    @row = @discovery.save_adaptive_case_source_link!(source_digest: @digest, base_revision: @row.version,
      case_id: @case, url: url, confirmation: true)
    requests = []
    mock_provider(proposal, requests) { @service.generate!(**args, paid_consent: true) }
    assert_equal 1, requests.size
    refute_includes requests.sole.to_json, url
    entry = @profile.ai_spend_entries.sole
    assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"] do
      @row = @discovery.save_adaptive_case_source_link!(source_digest: @digest, base_revision: @row.version,
        case_id: @case, url: "https://example.com/revised-private-source", confirmation: true)
      Net::HTTP.stub(:start, ->(*) { flunk "Private metadata must not rebill" }) do
        assert_equal "recoverable", @service.attempt_state(**args)
        recovered = @service.recover!(**args)
        assert_equal entry.request_digest, recovered.dig("recovered_from", "request_digest")
        assert_equal "evidence_gap", recovered.fetch("cases").sole.fetch("state")
        refute recovered.fetch("publication_allowed")
      end
    end
  end

  test "foreign aliases are billed as invalid without replay or persistence" do
    requests = []
    bad = proposal.merge("case_ids" => ["C999"])
    mock_provider(bad, requests) do
      assert_raises(Generation::Unavailable) { @service.generate!(**args, paid_consent: true) }
      assert_equal "invalid_result", @service.attempt_state(**args)
      assert_raises(Generation::Unavailable) { @service.generate!(**args, paid_consent: true) }
    end
    assert_equal 1, requests.size
    entry = @profile.ai_spend_entries.sole
    assert_equal "settled", entry.status
    refute entry.result.key?("proposal")
  end

  test "denied rights with no FAQ target never charge and foreign owner is rejected" do
    @row = review(@row, [fact("portfolio:case:#{@case}:sharing_rights", nil, "excluded", "No permission")])
    scoped = args.merge(service_ids: [])
    assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"] do
      Generation.stub(:enabled?, true) do
        Net::HTTP.stub(:start, ->(*) { flunk "No eligible targets must not call provider" }) do
          assert_equal "unavailable", @service.attempt_state(**scoped)
          assert_raises(Discovery::Invalid) { @service.generate!(**scoped, paid_consent: true) }
        end
      end
      assert_raises(ActiveRecord::RecordNotFound) { Generation.new(owner: make_test_owner("foreign-pf-generation@example.test"), profile: @profile) }
    end
  end

  test "uncertain portfolio FAQ charge blocks other adaptive operations" do
    Generation.stub(:enabled?, true) do
      Net::HTTP.stub(:start, ->(*) { raise Timeout::Error }) do
        assert_raises(Generation::Unavailable) { @service.generate!(**args, paid_consent: true) }
      end
      assert_equal "uncertain", @service.attempt_state(**args)
      Net::HTTP.stub(:start, ->(*) { flunk "Uncertain charge must not retry" }) do
        assert_raises(Generation::Unavailable) { @service.generate!(**args, paid_consent: true) }
      end
    end
    [OwnerIntelligence::AdaptiveOpportunityGeneration, OwnerIntelligence::AdaptiveDiscoveryGeneration,
      OwnerIntelligence::AdaptiveEvidenceExtraction].each do |klass|
      assert klass.new(owner: @owner, profile: @profile).send(:unresolved?)
    end
    assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"] do
      assert_raises(OwnerIntelligence::ProfessionalDiscovery::Conflict) do
        @discovery.save_adaptive_case_source_link!(source_digest: @digest, base_revision: @row.version,
          case_id: @case, url: "https://example.com/private-source", confirmation: true)
      end
    end
    Tempfile.create(["synthetic-blocked", ".txt"]) do |file|
      file.write("Private fictional work note.\n")
      file.flush
      upload = ActionDispatch::Http::UploadedFile.new(tempfile: file, filename: "blocked.txt", type: "text/plain")
      assert_no_difference ["ProfessionalDiscoveryRevision.count", "ActiveStorage::Blob.count", "ActiveStorage::Attachment.count", "AiSpendEntry.count"] do
        assert_raises(Discovery::Conflict) do
          @discovery.save_adaptive_case_artifact!(source_digest: @digest, base_revision: @row.version,
            case_id: @case, upload: upload, remove: false, permission: true, confirmation: true)
        end
      end
    end
  end

  test "private case files never enter paid portfolio input and metadata revision recovers without rebill" do
    Tempfile.create(["synthetic-sewing", ".txt"]) do |file|
      file.write("Fictional sewing sample, private file canary.\n")
      file.flush
      upload = ActionDispatch::Http::UploadedFile.new(tempfile: file, filename: "private-sewing-notes.txt", type: "text/plain")
      @row = @discovery.save_adaptive_case_artifact!(source_digest: @digest, base_revision: @row.version,
        case_id: @case, upload: upload, remove: false, permission: true, confirmation: true)
      requests = []
      mock_provider(proposal, requests) { @service.generate!(**args, paid_consent: true) }
      assert_equal 1, requests.size
      refute_includes requests.sole.to_json, "private-sewing-notes.txt"
      refute_includes requests.sole.to_json, "private file canary"
      entry = @profile.ai_spend_entries.sole
      assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ActiveStorage::Attachment.count"] do
        @row = @discovery.save_adaptive_case_artifact!(source_digest: @digest, base_revision: @row.version,
          case_id: @case, upload: nil, remove: true, permission: false, confirmation: true)
        Net::HTTP.stub(:start, ->(*) { flunk "Private file metadata must not rebill" }) do
          assert_equal "recoverable", @service.attempt_state(**args)
          recovered = @service.recover!(**args)
          assert_equal entry.request_digest, recovered.dig("recovered_from", "request_digest")
          assert_equal "evidence_gap", recovered.fetch("cases").sole.fetch("state")
          refute recovered.fetch("publication_allowed")
        end
      end
    end
  end

  test "reviewed private evidence changes only its case state without sending file identity or bytes" do
    Tempfile.create(["synthetic-sewing-reviewed", ".txt"]) do |file|
      file.write("Fictional sewing sample, reviewed private file canary.\n")
      file.flush
      upload = ActionDispatch::Http::UploadedFile.new(tempfile: file, filename: "reviewed-sewing-notes.txt", type: "text/plain")
      @row = @discovery.save_adaptive_case_artifact!(source_digest: @digest, base_revision: @row.version,
        case_id: @case, upload: upload, remove: false, permission: true, confirmation: true)
      binding = @row.payload.fetch("case_artifacts").fetch(@case)
      @row = @discovery.review_adaptive_case_artifact!(source_digest: @digest, base_revision: @row.version,
        case_id: @case, attachment_id: binding.fetch("attachment_id"), revoke: false, confirmation: true)
      projection = @discovery.adaptive_context!(source_digest: @digest, base_revision: @row.version).fetch("projection")
      id = projection.fetch("sources").find { |_, source| source["private_case_id"] == @case }.first
      requests = []
      result = mock_provider(proposal, requests) { @service.generate!(**args, paid_consent: true) }
      assert_equal "rights_review_required", result.fetch("cases").sole.fetch("state")
      refute result.fetch("publication_allowed")
      [id, binding.fetch("sha256"), "reviewed-sewing-notes.txt", "reviewed private file canary"].each do |value|
        refute_includes requests.sole.to_json, value
      end
      assert_equal 1, @profile.ai_spend_entries.count
    end
  end

  test "exact owner excerpt is separately authorized selected and revocable without automatic publication" do
    excerpt = "Measured sleeve fit on synthetic sample"
    other = "Unrelated private material not selected"
    Tempfile.create(["synthetic-excerpt", ".txt"]) do |file|
      file.write("#{excerpt}\n#{other}\ncontact@example.test\n")
      file.flush
      upload = ActionDispatch::Http::UploadedFile.new(tempfile: file, filename: "private-excerpt-source.txt", type: "text/plain")
      @row = @discovery.save_adaptive_case_artifact!(source_digest: @digest, base_revision: @row.version,
        case_id: @case, upload: upload, remove: false, permission: true, confirmation: true)
      attachment = @row.payload.dig("case_artifacts", @case, "attachment_id")
      @row = @discovery.review_adaptive_case_artifact!(source_digest: @digest, base_revision: @row.version,
        case_id: @case, attachment_id: attachment, revoke: false, confirmation: true)
      grant = ->(text, confirmation = true) do
        @discovery.save_adaptive_case_ai_grant!(source_digest: @digest, base_revision: @row.version,
          case_id: @case, attachment_id: attachment, excerpt: text, revoke: false, confirmation: confirmation)
      end
      scope = -> { args.merge(service_ids: [], evidence_case_ids: [@case]) }
      assert_raises(Discovery::Invalid) { grant.call(excerpt) }
      @row = review(@row, [fact("portfolio:case:#{@case}:sharing_rights", "Limited permission for private case review")])
      rights_review = @row.payload.fetch("reviews").values.find { |r| r.dig("candidate", "criterion_id") == "portfolio:case:#{@case}:sharing_rights" }
      rights_id = @row.payload.fetch("reviews").key(rights_review)
      assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"] do
        assert_raises(Discovery::Invalid) { grant.call(excerpt, false) }
        assert_raises(Discovery::Invalid) { grant.call("Not in this file") }
        assert_raises(Discovery::Invalid) { grant.call("contact@example.test") }
        assert_equal "unavailable", @service.attempt_state(**scope.call)
        @row = grant.call(excerpt)
        assert_equal @row.id, grant.call(excerpt).id
        refute_includes @row.payload.to_json, excerpt
        assert_equal excerpt, @discovery.adaptive_case_artifact!(source_digest: @digest,
          base_revision: @row.version, case_id: @case).fetch("ai_excerpt")
        assert_equal "unavailable", @service.attempt_state(**scope.call.merge(service_ids: [@service_id]))
      end
      old_grant = @row.payload.dig("case_artifacts", @case, "ai_grant", "grant_id")
      requests = []
      mock_provider(proposal, requests) { @service.generate!(**args, paid_consent: true) }
      refute_includes requests.sole.to_json, excerpt
      result = nil
      mock_provider({ "case_ids" => ["C1"], "faq" => [] }, requests) do
        assert_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"], 1 do
          result = @service.generate!(**scope.call, paid_consent: true)
          assert_equal result, @service.generate!(**scope.call, paid_consent: true)
        end
      end
      assert_equal 2, requests.size
      assert_includes requests.last.to_json, excerpt
      [other, "contact@example.test", "private-excerpt-source.txt", old_grant, @case, "PRIVATE_CONTRIBUTION_CANARY"].each do |value|
        refute_includes requests.last.to_json, value
      end
      assert_equal @case, result.fetch("cases").sole.fetch("case_id")
      assert_equal "incomplete", result.fetch("cases").sole.fetch("state")
      refute result.fetch("publication_allowed")
      assert_equal [], result.fetch("faq")
      refute_includes @profile.ai_spend_entries.map(&:result).to_json, excerpt
      Net::HTTP.stub(:start, ->(*) { flunk "Review and withdrawal must be free" }) do
        assert_equal result, @service.recover!(**scope.call)
        assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"] do
          candidate_id = result.fetch("cases").sole.fetch("id")
          @row = @discovery.apply_adaptive_commercial_review!(source_digest: @digest, base_revision: @row.version,
            kind: "portfolio_faq", selection: scope.call.slice(:case_ids, :service_ids, :policy_ids, :evidence_case_ids).stringify_keys,
            expected_digest: result.fetch("digest"), decisions: { candidate_id => "accept" }, confirmation: true)
          refute_includes @row.payload.to_json, excerpt
          @row = @discovery.revoke_adaptive_review!(source_digest: @digest, base_revision: @row.version,
            candidate_id: rights_id, confirmation: true)
          assert_nil @row.payload.dig("case_artifacts", @case, "ai_grant")
          assert_equal "unavailable", @service.attempt_state(**scope.call)
          @row = review(@row, [fact("portfolio:case:#{@case}:sharing_rights", "Limited permission for private case review")])
          assert_nil @row.payload.dig("case_artifacts", @case, "ai_grant")
          @row = grant.call(excerpt)
          refute_equal old_grant, @row.payload.dig("case_artifacts", @case, "ai_grant", "grant_id")
          @row = @discovery.save_adaptive_case_ai_grant!(source_digest: @digest, base_revision: @row.version,
            case_id: @case, attachment_id: attachment, excerpt: nil, revoke: true, confirmation: true)
          assert_equal "unavailable", @service.attempt_state(**scope.call)
        end
      end
    end
  end

  test "structured B1 draft preserves exact reviewed fields and isolates historical and missing evidence" do
    # Fictional B1 case, not evidence of a real customer project.
    @owner = make_test_owner("portfolio-b1-draft@example.test")
    @profile = @owner.create_owner_workspace!.create_professional_profile!
    @discovery = Discovery.new(owner: @owner, profile: @profile)
    @service = Generation.new(owner: @owner, profile: @profile)
    @digest = @discovery.read.fetch("source_digest")
    @discovery.append_round!(source_digest: @digest, base_revision: 0, locale: "en", proposal: { "questions" => [
      { "text" => "Which practice case did you actually perform?", "multiple" => false, "options" => ["Booking duplicate prevention", "Different work"], "source_ids" => [] },
      { "text" => "Which separate practice case did you perform?", "multiple" => false, "options" => ["CSV report cleanup", "Different work"], "source_ids" => [] }
    ] })
    row = @discovery.save_answer!(source_digest: @digest, base_revision: 1, question_id: "Q-1", selected: ["O-1"],
      note: "Existing Rails booking form duplicated slots. I repaired the API and added a unique constraint and parallel submission tests. Synthetic tests accepted only one booking.")
    row = @discovery.save_answer!(source_digest: @digest, base_revision: row.version, question_id: "Q-2", selected: ["O-1"], note: "")
    row = @discovery.start_adaptive!(source_digest: @digest, base_revision: row.version, locale: "en", confirmation: true)
    row = @discovery.register_adaptive_entities!(source_digest: @digest, base_revision: row.version, confirmation: true,
      declarations: [{ "kind" => "case", "label" => "Booking concurrency repair", "source_ids" => ["Q-1"] },
        { "kind" => "case", "label" => "CSV report cleanup", "source_ids" => ["Q-2"] }])
    @case = row.payload.fetch("entities").find { |entity| entity.fetch("label") == "Booking concurrency repair" }.fetch("id")
    other_case = row.payload.fetch("entities").find { |entity| entity.fetch("label") == "CSV report cleanup" }.fetch("id")
    @row = row
    scope = -> { { source_digest: @digest, base_revision: @row.version, case_ids: [@case], service_ids: [], policy_ids: [] } }
    binding = { source_digest: @digest, base_revision: row.version, case_id: @case, confirmation: true }
    old = @discovery.adaptive_assortment!(source_digest: @digest, base_revision: row.version).fetch("cases")
    old_case = old.find { |item| item.fetch("id") == @case }
    other = old.find { |item| item.fetch("id") == other_case }
    refute GuidedDiscovery::PortfolioFaqContext.structured_case?(old_case)
    assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ServiceOffering.count", "ProfessionalContextSnapshot.count"] do
      assert_raises(Discovery::Invalid) { @discovery.prepare_adaptive_case_draft!(**binding.merge(confirmation: false)) }
      assert_raises(ActiveRecord::RecordNotFound) { @discovery.prepare_adaptive_case_draft!(**binding.merge(case_id: "E-#{"0" * 64}")) }
      assert_difference "ProfessionalDiscoveryRevision.count", 1 do
        @row = @discovery.prepare_adaptive_case_draft!(**binding)
        assert_equal @row.id, @discovery.prepare_adaptive_case_draft!(**binding).id
        assert_equal @row.id, @discovery.prepare_adaptive_case_draft!(**binding.merge(base_revision: @row.version)).id
      end
      current = @discovery.adaptive_assortment!(source_digest: @digest, base_revision: @row.version).fetch("cases")
      draft_case = current.find { |item| item.fetch("id") == @case }
      assert GuidedDiscovery::PortfolioFaqContext.structured_case?(draft_case)
      assert_equal other, current.find { |item| item.fetch("id") == other_case }
      assert_equal %w[case_methods case_problem case_solution], (draft_case.fetch("facts").keys - old_case.fetch("facts").keys).sort
      assert_equal %w[missing missing missing], draft_case.fetch("facts").slice(*GuidedDiscovery::Quality::CASE_DRAFT_FIELDS).values.map { |f| f.fetch("status") }
      refute row.reload.payload.fetch("entities").find { |item| item.fetch("id") == @case }.key?("case_draft_version")
      assert_raises(Discovery::Invalid) { review(@row, [fact("portfolio:case:#{@case}:case_methods", "Rails")]) }
      @row = review(@row, [
        fact("portfolio:case:#{@case}:case_problem", "Duplicate submissions for an appointment slot"),
        fact("portfolio:case:#{@case}:contribution", "Personally repaired the existing booking API"),
        fact("portfolio:case:#{@case}:case_solution", "Unique constraint and concurrent submission tests"),
        fact("portfolio:case:#{@case}:outcome", "One accepted booking in synthetic concurrency tests"),
        fact("portfolio:case:#{@case}:case_methods", ["Ruby on Rails", "PostgreSQL", "Minitest"]),
        fact("portfolio:case:#{@case}:sharing_rights", "Private synthetic practice case")
      ])
    end
    requests = []
    result = nil
    mock_provider({ "case_ids" => ["C1"], "faq" => [] }, requests) do
      assert_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"], 1 do
        result = @service.generate!(**scope.call, paid_consent: true)
        assert_equal result, @service.generate!(**scope.call, paid_consent: true)
      end
    end
    assert_equal 1, requests.size
    assert_includes requests.sole.to_json, "case_problem"
    assert_includes requests.sole.to_json, "structured case draft"
    ["Booking concurrency repair", "Duplicate submissions", "Ruby on Rails", "CSV report cleanup", @case].each do |value|
      refute_includes requests.sole.to_json, value
    end
    candidate = result.fetch("cases").sole
    sections = GuidedDiscovery::PortfolioFaqContext.case_draft_sections(candidate)
    assert_equal ["Duplicate submissions for an appointment slot", "Personally repaired the existing booking API",
      "Unique constraint and concurrent submission tests", "One accepted booking in synthetic concurrency tests",
      ["Ruby on Rails", "PostgreSQL", "Minitest"]], sections.fetch("narrative").map { |f| f.fetch("value") }
    assert sections.fetch("narrative").all? { |f| f.fetch("status") == "satisfied" && f.fetch("source_refs").any? }
    assert_equal "missing", sections.fetch("evidence").first.fetch("status")
    assert_equal "evidence_gap", candidate.fetch("state")
    refute candidate.fetch("publication_allowed")
    assert_equal [], result.fetch("faq")
    refute_includes @profile.ai_spend_entries.sole.result.to_json, "Duplicate submissions"
    Net::HTTP.stub(:start, ->(*) { flunk "Review or handoff must not invoke AI" }) do
      assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ServiceOffering.count", "ProfessionalContextSnapshot.count"] do
        @row = @discovery.apply_adaptive_commercial_review!(source_digest: @digest, base_revision: @row.version, kind: "portfolio_faq",
          selection: scope.call.slice(:case_ids, :service_ids, :policy_ids).stringify_keys,
          expected_digest: result.fetch("digest"), decisions: { candidate.fetch("id") => "accept" }, confirmation: true)
        retained = @discovery.adaptive_commercial_handoff!(source_digest: @digest, base_revision: @row.version, candidate_ids: [candidate.fetch("id")])
        assert_equal candidate, retained.fetch("candidates").sole.fetch("candidate")
        refute retained.fetch("compiler_ready")
        @row = @discovery.save_adaptive_answer!(source_digest: @digest, base_revision: @row.version, question_id: "Q-1", selected: ["O-2"], note: "")
        stale = @discovery.adaptive_commercial_handoff!(source_digest: @digest, base_revision: @row.version, candidate_ids: [candidate.fetch("id")])
        assert_equal "revalidation_required", stale.fetch("candidates").sole.fetch("state")
        refute stale.fetch("candidates").sole.key?("candidate")
        assert_equal "unavailable", @service.attempt_state(**scope.call)
        current = @discovery.adaptive_assortment!(source_digest: @digest, base_revision: @row.version).fetch("cases")
        assert_equal other, current.find { |item| item.fetch("id") == other_case }
      end
    end
  end

  test "explicit portfolio FAQ review retains private gap and preserves existing manual FAQ" do
    requests = []
    preview = nil
    mock_provider(proposal, requests) { preview = @service.generate!(**args, paid_consent: true) }
    case_id = preview.fetch("cases").sole.fetch("id")
    faq_id = preview.fetch("faq").sole.fetch("id")
    command = { source_digest: @digest, base_revision: @row.version, kind: "portfolio_faq",
      selection: { "case_ids" => [@case], "service_ids" => [@service_id], "policy_ids" => [] },
      expected_digest: preview.fetch("digest"), decisions: { case_id => "reject", faq_id => "accept" }, confirmation: true }
    Generation.stub(:enabled?, false) do
      Net::HTTP.stub(:start, ->(*) { flunk "Review must not call provider" }) do
        assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ServiceOffering.count", "ProfessionalContextSnapshot.count"] do
          reviewed = @discovery.apply_adaptive_commercial_review!(**command)
          assert_equal @row.payload.fetch("reviews"), reviewed.payload.fetch("reviews")
          assert_equal [faq_id], reviewed.payload.fetch("commercial_candidates").keys
          assert_equal "PRIVATE_PRICE_CANARY", reviewed.payload.dig("commercial_candidates", faq_id, "candidate", "answer_facts", 0, "reason")
          record = reviewed.payload.fetch("commercial_reviews").values.sole
          assert_equal "rejected", record.dig("decisions", case_id, "outcome")
          assert_equal "retained", record.dig("decisions", faq_id, "outcome")
          assert_equal reviewed.id, @discovery.apply_adaptive_commercial_review!(**command).id
        end
      end
    end
    assert_equal 1, requests.size
  end

  test "commercial handoff keeps accepted FAQ private and rejected case out" do
    requests = []
    preview = nil
    mock_provider(proposal, requests) { preview = @service.generate!(**args, paid_consent: true) }
    faq = preview.fetch("faq").sole
    id = faq.fetch("id")
    rejected = preview.fetch("cases").sole.fetch("id")
    reviewed = @discovery.apply_adaptive_commercial_review!(source_digest: @digest, base_revision: @row.version,
      kind: "portfolio_faq", selection: { "case_ids" => [@case], "service_ids" => [@service_id], "policy_ids" => [] },
      expected_digest: preview.fetch("digest"), decisions: { id => "accept", rejected => "reject" }, confirmation: true)
    selection = { source_digest: @digest, base_revision: reviewed.version, candidate_ids: [id] }
    Generation.stub(:enabled?, false) do
      Net::HTTP.stub(:start, ->(*) { flunk "Handoff must not call provider" }) do
        assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"] do
          handoff = @discovery.adaptive_commercial_handoff!(**selection)
          assert_equal 1, handoff.fetch("current_count")
          assert_equal faq, handoff.fetch("candidates").sole.fetch("candidate")
          assert_equal "owner_reviewed_hypothesis", handoff.fetch("candidates").sole.fetch("authority")
          refute handoff.fetch("compiler_ready")
          assert_raises(Discovery::Invalid) { @discovery.adaptive_commercial_handoff!(**selection.merge(candidate_ids: [rejected])) }
          assert_raises(ActiveRecord::RecordNotFound) { Discovery.new(owner: make_test_owner("foreign-handoff@example.test"), profile: @profile) }
        end
      end
    end
    assert_equal 1, requests.size
  end
end
