require "test_helper"
require_relative "../support/owner_service_catalogue_test_data"

class OwnerInvitationDraftsTest < ActionDispatch::IntegrationTest
  include OwnerServiceCatalogueTestData

  setup do
    @previous_pilot = ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"]
    @previous_key = ENV["XAI_API_KEY"]
    ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "true"
    ENV["XAI_API_KEY"] = "xai-synthetic-test-only-no-network-key"
    @owner = make_test_owner("draft-session-owner@example.test")
    @other = make_test_owner("draft-session-other@example.test")
    @client = make_test_client("draft-session-client@example.test")
    @workspace, @profile, = approved_profile_for(@owner)
    approved_profile_for(@other)
  end

  teardown do
    ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = @previous_pilot
    ENV["XAI_API_KEY"] = @previous_key
  end

  test "delivery preview is pilot and owner scoped and does not issue invitations" do
    draft = @workspace.invitation_draft_sessions.create!(
      creation_key: "e" * 32, title: "Synthetic delivery preview",
      goal: "Inspect the exact approved document", locale: "en", state: "ready")
    context = InvitationDraft::Context.new(owner: @owner, workspace: @workspace,
      allow_private_classifications: true)
    row = InvitationDraft::RevisionWriter.persist!(draft: draft, revision: draft.lock_version,
      context: context, payload: { "title" => draft.title, "blocks" => [{
        "id" => "R-1", "section" => "scope", "status" => "proposed",
        "human" => "Repair the form.", "technical" => "Review form validation.",
        "evidence_ids" => [context.evidence_ids.first]
      }] })
    path = delivery_preview_owner_invitation_draft_path(draft)
    assert_no_difference ["ClientRequestInvitation.count", "AiSpendEntry.count", "ProjectIntake.count",
      "InvitationDraftRevision.count", "ActivityEvent.count"] do
      get path, as: :json
      assert_response :unauthorized
      login(@owner)
      get path, as: :json
      assert_response :success
      assert_equal "no-store", response.headers["Cache-Control"]
      assert_equal row.client_document, data.fetch("client_document")
      assert_equal row.package_digest, data.fetch("package_digest")
      assert_equal true, data.fetch("approval_required")
      refute data.key?("owner_document")
      refute data.key?("context_digest")
      delete sign_out_path
      login(@other)
      get path, as: :json
      assert_response :not_found
      delete sign_out_path
      login(@client)
      get path, as: :json
      assert_response :unauthorized
      ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "false"
      get path, as: :json
      assert_response :not_found
    end
  end

  test "addressed review is owner scoped, rate limited and does not send" do
    draft = @workspace.invitation_draft_sessions.create!(
      creation_key: "f" * 32, title: "Synthetic recipient review", goal: "Review the recipient and document",
      locale: "en", state: "ready")
    context = InvitationDraft::Context.new(owner: @owner, workspace: @workspace,
      allow_private_classifications: true)
    row = InvitationDraft::RevisionWriter.persist!(draft: draft, revision: draft.lock_version,
      context: context, payload: { "title" => draft.title, "blocks" => [{
        "id" => "R-1", "section" => "scope", "status" => "proposed",
        "human" => "Repair the form.", "technical" => "Review validation.", "evidence_ids" => []
      }] })
    path = delivery_review_owner_invitation_draft_path(draft)
    input = { recipient_email: @client.email, project_type: "rails_bugfix" }
    assert_no_difference ["ClientRequestInvitation.count", "WorkspaceContact.count", "AiSpendEntry.count",
      "ProjectIntake.count", "ActivityEvent.count", "DomainOutboxEvent.count"] do
      post path, params: input, as: :json
      assert_response :unauthorized
      login(@other)
      post path, params: input, as: :json
      assert_response :not_found
      delete sign_out_path
      login(@owner)
      post path, params: input, as: :json
      assert_response :success
      assert_equal row.client_document, data.fetch("client_document")
      assert_equal @client.email, data.fetch("recipient_email")
      assert data.fetch("review_token").present?
      refute data.key?("owner_document")
      assert_equal "no-store", response.headers["Cache-Control"]
      post path, params: input.merge(recipient_email: "missing@example.test"), as: :json
      assert_response :unprocessable_entity
      8.times do
        post path, params: input, as: :json
        assert_response :success
      end
      # The counter uses PostgreSQL clock_timestamp(), not Rails time travel.
      # Requests can straddle a real minute boundary. Require a real HTTP 429
      # and the exact eleventh attempt in the actual database window.
      digest = OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base,
        "rc-signup-limit:addressed_invite_owner:#{@owner.id}")
      windows = SignupRateWindow.where(purpose: "addressed_invite_owner", identity_digest: digest)
      blocked = false
      21.times do
        post path, params: input, as: :json
        if response.status == 429
          assert_response :too_many_requests
          assert_equal 11, windows.order(window_start_epoch: :desc).first.attempts
          blocked = true
          break
        end
        assert_response :success
        assert_operator windows.order(window_start_epoch: :desc).first.attempts, :<=, 10
      end
      assert blocked, "Expected the real database-backed limit to reject the eleventh request in a minute"
    end
  end

  test "explicit signed delivery creates one receipt and rejects unauthorized or changed approval" do
    draft = @workspace.invitation_draft_sessions.create!(
      creation_key: "b" * 32, title: "Synthetic exact delivery", goal: "Review before sending", locale: "en", state: "ready")
    context = InvitationDraft::Context.new(owner: @owner, workspace: @workspace,
      allow_private_classifications: true)
    row = InvitationDraft::RevisionWriter.persist!(draft: draft, revision: draft.lock_version,
      context: context, payload: { "title" => draft.title, "blocks" => [{
        "id" => "R-1", "section" => "scope", "status" => "proposed",
        "human" => "Repair the form.", "technical" => "Review validation.", "evidence_ids" => []
      }] })
    login(@owner)
    post delivery_review_owner_invitation_draft_path(draft), params: {
      recipient_email: @client.email, project_type: "rails_bugfix" }, as: :json
    assert_response :success
    token = data.fetch("review_token")
    path = deliver_owner_invitation_draft_path(draft)
    assert_no_difference ["ClientRequestInvitation.count", "AiSpendEntry.count", "ProjectIntake.count"] do
      post path, params: { review_token: token, share_approved: false }, as: :json
      assert_response :unprocessable_entity
      post path, params: { review_token: token + "tampered", share_approved: true }, as: :json
      assert_response :unprocessable_entity
      delete sign_out_path
      login(@other)
      post path, params: { review_token: token, share_approved: true }, as: :json
      assert_response :not_found
      delete sign_out_path
      login(@owner)
    end
    assert_no_difference ["AiSpendEntry.count", "ProjectIntake.count"] do
      assert_difference "ClientRequestInvitation.count", 1 do
        post path, params: { review_token: token, share_approved: true }, as: :json
        assert_response :created
      end
      invitation = @workspace.client_request_invitations.find(data.fetch("invitation_id"))
      assert_equal row.id, invitation.invitation_draft_revision_id
      assert_equal @client.id, invitation.recipient_user_id
      assert_equal owner_invitation_path(invitation), data.fetch("redirect_url")
      refute data.key?("url")
      assert_no_difference ["ClientRequestInvitation.count", "DomainOutboxEvent.count"] do
        post path, params: { review_token: token, share_approved: true }, as: :json
        assert_response :created
        assert_equal invitation.id, data.fetch("invitation_id")
      end
    end
  end

  test "reviewed task plan uses existing session budget and ledger once and never applies or leaks context" do
    draft = @workspace.invitation_draft_sessions.create!(creation_key: "5" * 32,
      title: "PRIVATE_TASK_TITLE", goal: "PRIVATE_TASK_GOAL", locale: "en")
    brief = "Suggest a fictional next step based on the saved task state."
    review_path = task_context_review_owner_invitation_draft_path(draft)
    plan_path = task_plan_owner_invitation_draft_path(draft)
    response_payload = Struct.new(:code, :body).new("200", JSON.generate(
      status: "completed", id: "synthetic-task-plan",
      output: [{ type: "message", content: [{ type: "output_text", text: JSON.generate(
        heading: "Synthetic next steps", draft: "Review the task with the owner and clarify unknown requirements.",
        questions: [], cautions: [], next_step: "Review the draft." ) }] }],
      usage: { input_tokens: 100, output_tokens: 100, total_tokens: 200, cost_in_usd_ticks: 120_000 }))
    requests = []
    http = Object.new
    http.define_singleton_method(:request) { |req| requests << JSON.parse(req.body); response_payload }
    login(@owner)
    post review_path, params: { operation: "plan_outline", brief: brief }, as: :json
    assert_response :success
    input = { brief: brief, review_token: data.fetch("review_token"), share_approved: true, paid_consent: true }
    OwnerIntelligence::Grok.stub(:enabled?, true) do
      IntakeAiQuota.stub(:reserve_call!, true) do
        Net::HTTP.stub(:start, ->(*_args, **_kwargs, &block) { block.call(http) }) do
          assert_no_difference "AiSpendEntry.count" do
            post plan_path, params: input, as: :json
            assert_response :service_unavailable
            assert_empty requests
          end
          InvitationDraft::SessionBudget.authorize!(draft, revision: draft.lock_version, cents: 20, consent: true)
          post review_path, params: { operation: "plan_outline", brief: brief }, as: :json
          assert_response :success
          review = data
          input[:review_token] = review.fetch("review_token")
          assert_no_difference "AiSpendEntry.count" do
            post plan_path, params: input.merge(share_approved: false), as: :json
            assert_response :unprocessable_entity
            post plan_path, params: input.merge(brief: "Changed fictional prompt after review"), as: :json
            assert_response :conflict
            assert_empty requests
          end
          assert_no_difference ["InvitationDraftRevision.count", "ClientRequestInvitation.count", "ProjectIntake.count"] do
            assert_difference "AiSpendEntry.count", 1 do
              post plan_path, params: input, as: :json
              assert_response :success
              assert data.fetch("current")
            end
          end
          entry = draft.ai_spend_entries.find(data.fetch("entry_id"))
          assert_equal OwnerAi::Composer::TASK_VERSION, entry.operation
          assert_equal "settled", entry.status
          assert_equal 120_000, entry.charged_ticks
          assert_equal 1, requests.size
          provider = JSON.parse(requests.first.fetch("input").last.fetch("content"))
          assert_equal review.fetch("provider_preview"), provider.fetch("reviewed_task_metadata")
          refute_includes JSON.generate(provider), draft.title
          refute_includes JSON.generate(provider), draft.goal
          refute_includes JSON.generate(provider), input.fetch(:review_token)
          assert_equal [], requests.first.fetch("tools")
          assert_equal false, requests.first.fetch("store")
          assert_no_difference "AiSpendEntry.count" do
            post plan_path, params: input, as: :json
            assert_response :success
            assert_equal entry.id, data.fetch("entry_id")
            assert_equal 1, requests.size
            get task_plan_result_owner_invitation_draft_path(draft, entry_id: entry.id), as: :json
            assert_response :success
            assert data.fetch("current")
            draft.reload.update!(goal: "Changed owner task after paid result")
            get task_plan_result_owner_invitation_draft_path(draft, entry_id: entry.id), as: :json
            assert_response :success
            refute data.fetch("current")
            post plan_path, params: input, as: :json
            assert_response :conflict
            assert_equal 1, requests.size
          end
          delete sign_out_path
          login(@other)
          get task_plan_result_owner_invitation_draft_path(draft, entry_id: entry.id), as: :json
          assert_response :not_found
          post plan_path, params: input, as: :json
          assert_response :not_found
          delete sign_out_path
          login(@client)
          post plan_path, params: input, as: :json
          assert_response :unauthorized
        end
      end
    end
  end

  test "task context review binds exact scoped metadata purpose brief profile and expiry without spending" do
    draft = @workspace.invitation_draft_sessions.create!(
      creation_key: "7" * 32, title: "PRIVATE_TASK_TITLE", goal: "PRIVATE_OWNER_GOAL", locale: "en")
    foreign = @other.owner_workspace.invitation_draft_sessions.create!(
      creation_key: "6" * 32, title: "Foreign task", goal: "Foreign private goal", locale: "en")
    path = task_context_review_owner_invitation_draft_path(draft)
    brief = "Outline a fictional next step using saved task metadata."
    input = { operation: "plan_outline", brief: brief }
    post path, params: input, as: :json
    assert_response :unauthorized
    login(@owner)
    assert_no_difference ["AiSpendEntry.count", "InvitationDraftSession.count",
      "ClientRequestInvitation.count", "ActivityEvent.count", "DomainOutboxEvent.count"] do
      post path, params: input, as: :json
      assert_response :success
      assert_equal "no-store", response.headers["Cache-Control"]
      assert_equal "noindex, nofollow", response.headers["X-Robots-Tag"]
      review = data
      assert_equal "not_authorized", review.fetch("provider_sharing")
      assert_equal 1, review.fetch("approved_profile_version")
      preview = review.fetch("provider_preview")
      assert_equal %w[latest_document_number more_receipts receipts task_revision task_state version], preview.keys.sort
      refute_includes JSON.generate(preview), draft.title
      refute_includes JSON.generate(preview), draft.goal
      args = { owner: @owner, draft_id: draft.id, operation: "plan_outline", brief: brief,
        review_token: review.fetch("review_token"), share_approved: true, paid_consent: true }
      assert_equal preview, OwnerAi::TaskContextReview.authorize!(**args)

      [{ share_approved: false }, { share_approved: "true" }, { paid_consent: false },
       { owner: @other }, { owner: @client }, { draft_id: foreign.id },
       { operation: "service_copy" }, { review_token: args.fetch(:review_token) + "tampered" }].each do |change|
        assert_raises(InvitationDraftSession::Invalid) do
          OwnerAi::TaskContextReview.authorize!(**args.merge(change))
        end
      end
      assert_raises(InvitationDraftSession::Conflict) do
        OwnerAi::TaskContextReview.authorize!(**args.merge(brief: "Changed fictional task plan"))
      end
      travel 11.minutes do
        assert_raises(InvitationDraftSession::Invalid) do
          OwnerAi::TaskContextReview.authorize!(**args)
        end
      end
      draft.update!(goal: "Changed owner goal")
      assert_raises(InvitationDraftSession::Conflict) do
        OwnerAi::TaskContextReview.authorize!(**args)
      end
      post path, params: input, as: :json
      assert_response :success
      fresh = args.merge(review_token: data.fetch("review_token"))
      assert_equal data.fetch("provider_preview"), OwnerAi::TaskContextReview.authorize!(**fresh)
      @profile.update!(onboarding_state: "draft")
      assert_raises(InvitationDraftSession::Conflict) do
        OwnerAi::TaskContextReview.authorize!(**fresh)
      end
      post task_context_review_owner_invitation_draft_path(foreign), params: input, as: :json
      assert_response :not_found
      post path, params: input.merge(operation: "service_copy"), as: :json
      assert_response :unprocessable_entity
      ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "false"
      post path, params: input, as: :json
      assert_response :not_found
      assert_raises(InvitationDraftSession::Invalid) do
        OwnerAi::TaskContextReview.authorize!(**fresh)
      end
    end
  end

  test "local owner task context reads canonical receipt states without private client edits or provider spend" do
    draft = @workspace.invitation_draft_sessions.create!(
      creation_key: "9" * 32, title: "Private synthetic task title",
      goal: "OWNER_PRIVATE_GOAL_NOT_IN_METADATA", locale: "en", state: "ready")
    foreign = @other.owner_workspace.invitation_draft_sessions.create!(
      creation_key: "8" * 32, title: "Foreign task", goal: "FOREIGN_PRIVATE_GOAL", locale: "en")
    context = InvitationDraft::Context.new(owner: @owner, workspace: @workspace,
      allow_private_classifications: true)
    row = InvitationDraft::RevisionWriter.persist!(draft: draft, revision: draft.lock_version,
      context: context, payload: { "title" => draft.title, "blocks" => [{
        "id" => "R-1", "section" => "scope", "status" => "proposed",
        "human" => "Private synthetic client document.", "technical" => "Private technical details.",
        "evidence_ids" => []
      }] })
    path = owner_invitation_draft_path(draft, ai_context: "1")
    get path
    assert_response :unauthorized
    login(@owner)
    assert_no_difference ["AiSpendEntry.count", "ActivityEvent.count", "DomainOutboxEvent.count"] do
      get path
      assert_response :success
      assert_equal "no-store", response.headers["Cache-Control"]
      assert_equal "noindex, nofollow", response.headers["X-Robots-Tag"]
      assert_equal draft.reload.lock_version, data.fetch("task_revision")
      assert_equal row.number, data.fetch("latest_document_number")
      assert_empty data.fetch("receipts")
      assert_equal "not_authorized", data.fetch("provider_sharing")
      assert_equal %w[context_revision latest_document_number more_receipts provider_sharing receipts task_id task_revision task_state version], data.keys.sort
      refute_includes response.body, draft.goal
      refute_includes response.body, draft.title
      get owner_invitation_draft_path(foreign, ai_context: "1")
      assert_response :not_found
    end
    empty = OwnerAi::TaskContext.read(owner: @owner, draft_id: draft.id)
    review = InvitationDraft::DeliveryReview.prepare(owner: @owner, draft: draft,
      recipient_email: @client.email, project_type: "rails_bugfix")
    invitation = InvitationDraft::DeliveryReview.deliver!(owner: @owner, draft: draft,
      review_token: review.fetch(:review_token), share_approved: true)
    issued = OwnerAi::TaskContext.read(owner: @owner, draft_id: draft.id)
    assert_equal [{ "id" => invitation.id, "document_number" => row.number, "state" => "invited" }], issued.fetch("receipts")
    refute_equal empty.fetch("context_revision"), issued.fetch("context_revision")

    delete sign_out_path
    login(@client)
    get path
    assert_response :unauthorized
    assert_raises(ActiveRecord::RecordNotFound) do
      OwnerAi::TaskContext.read(owner: @client, draft_id: draft.id)
    end
    assert_raises(ActiveRecord::RecordNotFound) do
      OwnerAi::TaskContext.read(owner: @other, draft_id: draft.id)
    end
    assert_no_difference ["AiSpendEntry.count", "ProjectIntake.count", "ClientRequestInvitation.count"] do
      get addressed_client_invitation_path(invitation)
      assert_response :success
      assert_select ".wa-client-document .wa-inv-workspace__requirement", count: 1
      assert_select ".wa-client-document .wa-prose", text: "Private synthetic client document."
      assert_select ".wa-client-document details:not([open]) pre", count: 1
      assert_select ".wa-e2-entry__guidance li", count: 3
      refute_includes response.body, draft.goal
      refute_includes response.body, row.owner_digest
      refute_includes response.body, invitation.token_digest
    end
    post claim_addressed_client_invitation_path(invitation)
    assert_response :see_other
    intake = invitation.reload.project_intake
    claimed = OwnerAi::TaskContext.read(owner: @owner, draft_id: draft.id)
    assert_equal "claimed", claimed.fetch("receipts").first.fetch("state")
    refute_equal issued.fetch("context_revision"), claimed.fetch("context_revision")
    service = Intake::ContextualDiscovery.new(intake: intake, client: @client)
    plan = service.plan
    question = plan.fetch("questions").first
    patch client_request_path(intake), params: {
      context_digest: plan.fetch("digest"), question_id: question.fetch("id"),
      option_id: "clarify", note: "PRIVATE_CLIENT_NOTE_NOT_IN_CONTEXT", base_revision: "0"
    }
    assert_response :see_other
    assert_equal "PRIVATE_CLIENT_NOTE_NOT_IN_CONTEXT", service.review.fetch("questions").first.dig("answer", "note")
    assert_equal claimed, OwnerAi::TaskContext.read(owner: @owner, draft_id: draft.id)
    post submit_client_request_path(intake), params: { review_digest: Intake::ContextualDiscovery.receipt_digest(service.review) }
    assert_response :see_other
    submitted = OwnerAi::TaskContext.read(owner: @owner, draft_id: draft.id)
    assert_equal "submitted", submitted.fetch("receipts").first.fetch("state")
    refute_equal claimed.fetch("context_revision"), submitted.fetch("context_revision")
    post submit_client_request_path(intake)
    assert_response :see_other
    assert_equal submitted, OwnerAi::TaskContext.read(owner: @owner, draft_id: draft.id)

    delete sign_out_path
    login(@owner)
    assert_no_difference ["AiSpendEntry.count", "ActivityEvent.count", "DomainOutboxEvent.count"] do
      get path
      assert_response :success
      assert_equal submitted, data
      refute_includes response.body, "PRIVATE_CLIENT"
      refute_includes response.body, @client.email
      refute_includes response.body, invitation.token_digest
      refute_includes response.body, "Private technical details."
    end
  end

  test "calendar projects canonical saved drafts at their local creation and latest update, never recovery" do
    catalog = InvitationDraft::Selection.new(owner: @owner, workspace: @workspace).catalog(locale: "en")
    category = catalog.fetch(:categories).find { |row| row.fetch(:label) == "Ruby on Rails" }
    selection = { catalog_digest: catalog.fetch(:digest), notes: "Synthetic private canonical note",
      items: [{ category_id: category.fetch(:id), operations: ["repair"], scopes: ["single"], situation: "existing" }] }
    created_at = Time.zone.local(2026, 12, 2, 23, 56)
    updated_at = Time.zone.local(2026, 12, 3, 0, 39)
    draft = nil
    # Authenticate inside the simulated clock; changes cross midnight
    # within the actual eight-hour session lifetime.
    travel_to created_at do
      login(@owner)
      post owner_invitation_drafts_path, params: { creation_key: "d" * 32, locale: "en", selection: selection }, as: :json
      assert_response :created
      draft = @workspace.invitation_draft_sessions.find(data.fetch("id"))
    end
    travel_to updated_at do
      patch update_selection_owner_invitation_draft_path(draft), params: {
        revision: draft.lock_version, locale: "en", selection: selection.merge(notes: "Updated synthetic private note")
      }, as: :json
      assert_response :success
      draft.reload
    end
    travel_to Time.zone.local(2026, 12, 3, 1, 0) do
      patch save_selection_checkpoint_owner_invitation_draft_path(draft), params: {
        checkpoint_version: nil, base_revision: draft.lock_version, locale: "en",
        selection: selection.merge(notes: "Synthetic recovery must not appear")
      }, as: :json
      assert_response :success
    end
    # Return to the actual clock with a fresh authenticated session.
    login(@owner)
    other_draft = @other.owner_workspace.invitation_draft_sessions.create!(
      creation_key: "f" * 32, title: "Foreign calendar synthetic draft", goal: "Private foreign synthetic goal",
      locale: "en", created_at: created_at, updated_at: created_at
    )
    link = owner_invitation_composer_path(draft_id: draft.id)
    foreign_link = owner_invitation_composer_path(draft_id: other_draft.id)
    reads = [root_path(start_date: "2026-12-02"), calendar_day_path(date: "2026-12-02"),
      calendar_hour_path(date: "2026-12-02", hour: 23), calendar_day_path(date: "2026-12-03"),
      calendar_hour_path(date: "2026-12-03", hour: 0)]
    assert_no_difference ["ActivityEvent.count", "AiSpendEntry.count", "ClientRequestInvitation.count",
      "ProjectIntake.count", "Consultation.count", "InvitationSelectionCheckpoint.count"] do
      reads.each do |path|
        get path
        assert_response :success
        assert_equal "no-store", response.headers["Cache-Control"]
        assert_select "a[href=?]", link, minimum: 1
        assert_select "a[href=?]", foreign_link, count: 0
        refute_includes response.body, "Foreign calendar synthetic draft"
        refute_includes response.body, "Synthetic recovery must not appear"
        refute_includes response.body, "Updated synthetic private note"
      end
      get calendar_hour_path(date: "2026-12-03", hour: 1)
      assert_response :success
      assert_select "a[href=?]", link, count: 0
      get calendar_hour_path(date: "2026-12-02", hour: 22)
      assert_response :success
      assert_select "a[href=?]", link, count: 0
      rows = Calendar::OwnerActivity.between(workspace: @workspace, from: created_at.beginning_of_day,
        through: updated_at.end_of_day, include_invitation_drafts: true).select { |item| item[:kind] == :invitation_draft }
      assert_equal ["invitation_draft_selection_saved", "invitation_draft_created"], rows.map { |item| item[:status] }
      assert_equal [updated_at, created_at], rows.map { |item| item[:created_at] }
      assert_equal 2, rows.map { |item| item.fetch(:event_id) }.uniq.size
      assert rows.all? { |item| item[:projection_key].nil? }
      assert_equal updated_at, draft.reload.updated_at
      ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "false"
      reads.each do |path|
        get path
        assert_response :success
        assert_select "a[href=?]", link, count: 0
      end
      ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "true"
      delete sign_out_path
      login(@other)
      get root_path(start_date: "2026-12-02")
      assert_response :success
      assert_select "a[href=?]", link, count: 0
      delete sign_out_path
      login(@client)
      get root_path(start_date: "2026-12-02")
      assert_select "a[href=?]", link, count: 0
      delete sign_out_path
      get root_path(start_date: "2026-12-02")
      assert_select "a[href=?]", link, count: 0
    end
  end

  test "library and journal show private canonical drafts without fake artifacts or event exports" do
    login(@owner)
    created = Time.zone.local(2026, 12, 2, 19, 56)
    updated = Time.zone.local(2026, 12, 3, 11, 39)
    draft = @workspace.invitation_draft_sessions.create!(creation_key: "a" * 32,
      title: "Synthetic library task", goal: "Private canonical detail", locale: "en",
      created_at: created, updated_at: updated)
    other = @other.owner_workspace.invitation_draft_sessions.create!(creation_key: "b" * 32,
      title: "Foreign library task", goal: "Private foreign detail", locale: "en",
      created_at: created, updated_at: updated)
    InvitationSelectionCheckpoint.create!(invitation_draft_session: draft,
      base_revision: draft.lock_version, version: "c" * 32, catalog_digest: "d" * 64,
      locale: "en", selection_payload: { "notes" => "Private recovery detail" })
    link = owner_invitation_composer_path(draft_id: draft.id)
    foreign = owner_invitation_composer_path(draft_id: other.id)
    assert_no_difference ["ActivityEvent.count", "AiSpendEntry.count", "ClientRequestInvitation.count",
      "ProjectIntake.count", "Consultation.count", "InvitationSelectionCheckpoint.count"] do
      get owner_artifacts_path(kind: "invitation_draft")
      assert_response :success
      assert_includes response.headers["Cache-Control"], "no-store"
      assert_select "[data-kind='invitation_draft'][data-invitation-draft-id='#{draft.id}'] a[href=?]", link, count: 1
      assert_select "a[href=?]", foreign, count: 0
      assert_select "a[href=?]", export_owner_artifact_path(kind: "invitation_draft", id: draft.id), count: 0
      refute_includes response.body, "Private canonical detail"
      refute_includes response.body, "Private recovery detail"
      get export_owner_artifact_path(kind: "invitation_draft", id: draft.id)
      assert_response :not_found
      get owner_activity_events_path(kind: "invitation_draft")
      assert_response :success
      assert_includes response.headers["Cache-Control"], "no-store"
      assert_select "[data-draft-projection-key] a[href=?]", link, count: 2
      assert_select "a[href=?]", foreign, count: 0
      refute_includes response.body, "Private recovery detail"
      refute_includes response.body, "Private canonical detail"
      get owner_activity_events_path(kind: "invitation_draft", from: "2026-12-03", to: "2026-12-03")
      assert_response :success
      assert_select "[data-draft-projection-key='invitation-draft:#{draft.id}:updated']", count: 1
      assert_select "[data-draft-projection-key='invitation-draft:#{draft.id}:created']", count: 0
      get owner_activity_events_path(kind: "invitation_draft", q: "nonmatching")
      assert_response :success
      assert_select "[data-draft-projection-key]", count: 0
      ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "false"
      [owner_artifacts_path, owner_activity_events_path].each do |path|
        get path
        assert_response :success
        assert_select "a[href=?]", link, count: 0
      end
      ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "true"
      delete sign_out_path
      login(@other)
      [owner_artifacts_path, owner_activity_events_path].each do |path|
        get path
        assert_response :success
        assert_select "a[href=?]", link, count: 0
      end
      delete sign_out_path
      login(@client)
      [owner_artifacts_path, owner_activity_events_path].each do |path|
        get path
        assert_response :not_found
      end
      delete sign_out_path
      [owner_artifacts_path, owner_activity_events_path].each do |path|
        get path
        assert_response :not_found
      end
    end
  end

  test "selection checkpoint is private, incomplete, versioned and separate from canonical save" do
    login(@owner)
    catalog = InvitationDraft::Selection.new(owner: @owner, workspace: @workspace).catalog(locale: "en")
    category = catalog.fetch(:categories).find { |row| row.fetch(:label) == "Ruby on Rails" }
    complete = { catalog_digest: catalog.fetch(:digest), notes: "Original synthetic note",
      items: [{ category_id: category.fetch(:id), operations: ["repair"], scopes: ["single"], situation: "existing" }] }
    post owner_invitation_drafts_path, params: { creation_key: "e" * 32, locale: "en", selection: complete }, as: :json
    assert_response :created
    id, revision = data.values_at("id", "revision")
    draft = @workspace.invitation_draft_sessions.find(id)
    baseline = draft.attributes.deep_dup
    partial = complete.merge(notes: "  Unsaved synthetic note  ", items: [
      { category_id: category.fetch(:id), operations: [], scopes: [], situation: nil }
    ])
    payload = { checkpoint_version: nil, base_revision: revision, locale: "en", selection: partial }
    path = save_selection_checkpoint_owner_invitation_draft_path(id)
    assert_no_difference ["AiSpendEntry.count", "ClientRequestInvitation.count", "ProjectIntake.count"] do
      get selection_checkpoint_owner_invitation_draft_path(id)
      assert_response :success
      assert_nil data.fetch("checkpoint")
      patch path, params: payload.merge(selection: partial.merge(notes: "a" * 801)), as: :json
      assert_response :unprocessable_entity
      patch path, params: payload.merge(selection: partial.merge(items: [partial[:items].first.merge(category_id: "CAP-999999")])), as: :json
      assert_response :unprocessable_entity
      assert_difference "InvitationSelectionCheckpoint.count", 1 do
        patch path, params: payload, as: :json
        assert_response :success
      end
      first = data.fetch("checkpoint")
      version = first.fetch("version")
      assert first.fetch("restorable")
      assert_equal partial[:notes], first.fetch("selection").fetch("notes")
      assert_equal baseline, draft.reload.attributes
      patch path, params: payload, as: :json
      assert_response :conflict
      patch path, params: payload.merge(checkpoint_version: version, base_revision: revision + 1), as: :json
      assert_response :conflict
      get selection_checkpoint_owner_invitation_draft_path(id)
      assert_response :success
      assert_equal "no-store", response.headers["Cache-Control"]
      assert_equal first, data.fetch("checkpoint")
      get owner_invitation_draft_path(id)
      assert_response :success
      assert_not_includes response.body, "Unsaved synthetic note"
      patch path, params: payload.merge(checkpoint_version: version, selection: partial.merge(notes: "Second tab update")), as: :json
      assert_response :success
      second = data.fetch("checkpoint").fetch("version")
      refute_equal version, second
      delete discard_selection_checkpoint_owner_invitation_draft_path(id), params: { checkpoint_version: version }, as: :json
      assert_response :conflict
      patch update_selection_owner_invitation_draft_path(id), params: { revision: revision, locale: "en", selection: complete }, as: :json
      assert_response :conflict
      patch update_selection_owner_invitation_draft_path(id), params: {
        revision: revision, locale: "en", selection: partial, checkpoint_version: second
      }, as: :json
      assert_response :unprocessable_entity
      assert_equal second, InvitationSelectionCheckpoint.find_by!(invitation_draft_session_id: id).version
      assert_equal baseline, draft.reload.attributes
      patch update_selection_owner_invitation_draft_path(id), params: {
        revision: revision, locale: "en", selection: complete.merge(notes: "Explicit saved revision"), checkpoint_version: second
      }, as: :json
      assert_response :success
      assert_equal id, data.fetch("id")
      assert_equal revision + 1, data.fetch("revision")
      assert_nil InvitationSelectionCheckpoint.find_by(invitation_draft_session_id: id)
      revision = data.fetch("revision")
      patch path, params: payload.merge(base_revision: revision), as: :json
      assert_response :success
      third = data.fetch("checkpoint").fetch("version")
      refute_equal first.fetch("version"), third
      delete sign_out_path
      login(@other)
      get selection_checkpoint_owner_invitation_draft_path(id)
      assert_response :not_found
      patch path, params: payload.merge(checkpoint_version: third), as: :json
      assert_response :not_found
      delete discard_selection_checkpoint_owner_invitation_draft_path(id), params: { checkpoint_version: third }, as: :json
      assert_response :not_found
      delete sign_out_path
      login(@client)
      get selection_checkpoint_owner_invitation_draft_path(id)
      assert_response :unauthorized
      delete sign_out_path
      get selection_checkpoint_owner_invitation_draft_path(id)
      assert_response :unauthorized
      login(@owner)
      # Simulate an independent canonical revision; stale data is not restorable.
      draft.reload.update!(goal: "Independent synthetic canonical change")
      get selection_checkpoint_owner_invitation_draft_path(id)
      assert_response :success
      refute data.fetch("checkpoint").fetch("restorable")
      delete discard_selection_checkpoint_owner_invitation_draft_path(id), params: { checkpoint_version: third }, as: :json
      assert_response :no_content
      assert_nil InvitationSelectionCheckpoint.find_by(invitation_draft_session_id: id)
      ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "false"
      get selection_checkpoint_owner_invitation_draft_path(id)
      assert_response :not_found
    end
  end

  test "draft creation is idempotent and private, GET never spends" do
    login(@owner)
    assert_no_difference ["AiSpendEntry.count", "ClientRequestInvitation.count", "ProjectIntake.count"] do
      assert_difference(["InvitationDraftSession.count", "ActivityEvent.count"], 1) do
        post owner_invitation_drafts_path, params: attributes, as: :json
        assert_response :created
        @id = data.fetch("id")
        post owner_invitation_drafts_path, params: attributes, as: :json
        assert_response :created
        assert_equal @id, data.fetch("id")
        post owner_invitation_drafts_path, params: attributes.merge(title: "Different task"), as: :json
        assert_response :conflict
      end
      get owner_invitation_draft_path(@id)
      assert_response :success
      assert_equal "draft", data.fetch("state")
      assert_equal "no-store", response.headers["Cache-Control"]
      get owner_invitation_drafts_path
      assert_response :success
      assert_equal [@id], data.map { |row| row.fetch("id") }
      delete sign_out_path
      login(@other)
      get owner_invitation_draft_path(@id)
      assert_response :not_found
      patch answer_owner_invitation_draft_path(@id), params: {}, as: :json
      assert_response :not_found
      post discover_owner_invitation_draft_path(@id), params: { paid_consent: true, revision: 0 }, as: :json
      assert_response :not_found
      get owner_invitation_drafts_path
      assert_empty data
      delete sign_out_path
      login(@client)
      get owner_invitation_draft_path(@id)
      assert_response :unauthorized
      delete sign_out_path
      get owner_invitation_draft_path(@id)
      assert_response :unauthorized
    end
  end

  test "canonical save events are atomic and recovery or replay never creates duplicates" do
    login(@owner)
    catalog = InvitationDraft::Selection.new(owner: @owner, workspace: @workspace).catalog(locale: "en")
    category = catalog.fetch(:categories).find { |row| row.fetch(:label) == "Ruby on Rails" }
    selection = { catalog_digest: catalog.fetch(:digest), notes: "Synthetic initial private note",
      items: [{ category_id: category.fetch(:id), operations: ["repair"], scopes: ["single"], situation: "existing" }] }
    payload = { creation_key: "9" * 32, locale: "en", selection: selection }
    original = Activity::Recorder.method(:record_saved_task!)
    fail_after_record = ->(**args) do
      original.call(**args)
      raise ActiveRecord::RecordInvalid.new(args.fetch(:draft))
    end
    assert_no_difference ["AiSpendEntry.count", "ClientRequestInvitation.count", "ProjectIntake.count", "DomainOutboxEvent.count"] do
      assert_no_difference ["InvitationDraftSession.count", "ActivityEvent.count"] do
        Activity::Recorder.stub(:record_saved_task!, fail_after_record) do
          post owner_invitation_drafts_path, params: payload, as: :json
          assert_response :unprocessable_entity
        end
      end
      assert_difference ["InvitationDraftSession.count", "ActivityEvent.count"], 1 do
        post owner_invitation_drafts_path, params: payload, as: :json
        assert_response :created
      end
      draft = @workspace.invitation_draft_sessions.find(data.fetch("id"))
      revision = draft.lock_version
      events = @workspace.activity_events.where(subject_type: "InvitationDraftSession", subject_id: draft.id)
      creation = events.sole
      assert_equal "invitation_draft_created", creation.kind
      assert_equal draft.created_at, creation.occurred_at
      assert_equal "##{draft.id}", creation.title
      assert_equal({}, creation.metadata)
      assert_no_difference "ActivityEvent.count" do
        post owner_invitation_drafts_path, params: payload, as: :json
        assert_response :created
        assert_equal draft.id, data.fetch("id")
        post owner_invitation_drafts_path, params: payload.merge(selection: selection.merge(notes: "Different synthetic note")), as: :json
        assert_response :conflict
        patch update_selection_owner_invitation_draft_path(draft), params: {
          revision: revision, locale: "en", selection: selection
        }, as: :json
        assert_response :success
        assert_equal revision, data.fetch("revision")
        patch save_selection_checkpoint_owner_invitation_draft_path(draft), params: {
          checkpoint_version: nil, base_revision: revision, locale: "en", selection: selection
        }, as: :json
        assert_response :success
      end
      checkpoint = InvitationSelectionCheckpoint.find_by!(invitation_draft_session_id: draft.id)
      baseline = draft.reload.attributes.deep_dup
      changed = { revision: revision, locale: "en",
        selection: selection.merge(notes: "Synthetic changed private note"), checkpoint_version: checkpoint.version }
      assert_no_difference ["ActivityEvent.count", "InvitationSelectionCheckpoint.count"] do
        Activity::Recorder.stub(:record_saved_task!, fail_after_record) do
          patch update_selection_owner_invitation_draft_path(draft), params: changed, as: :json
          assert_response :unprocessable_entity
        end
        assert_equal baseline, draft.reload.attributes
        assert_equal checkpoint.version, checkpoint.reload.version
      end
      assert_difference "ActivityEvent.count", 1 do
        assert_difference "InvitationSelectionCheckpoint.count", -1 do
          patch update_selection_owner_invitation_draft_path(draft), params: changed, as: :json
          assert_response :success
        end
      end
      draft.reload
      edit = events.find_by!(kind: "invitation_draft_selection_saved")
      assert_equal revision + 1, draft.lock_version
      assert_equal draft.updated_at, edit.occurred_at
      assert_equal({ "version" => draft.lock_version }, edit.metadata)
      assert_equal "InvitationDraftSession:#{draft.id}:invitation_draft_selection_saved:v#{draft.lock_version}", edit.event_key
      assert_equal creation.attributes, events.find(creation.id).attributes
      refute_includes edit.attributes.to_json, "Synthetic"
      assert_no_difference "ActivityEvent.count" do
        patch update_selection_owner_invitation_draft_path(draft), params: changed, as: :json
        assert_response :conflict
        ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "false"
        post owner_invitation_drafts_path, params: payload.merge(creation_key: "8" * 32), as: :json
        assert_response :not_found
        patch update_selection_owner_invitation_draft_path(draft), params: changed, as: :json
        assert_response :not_found
      end
    end
  end

  test "private history links only owner drafts without spend" do
    mine = @workspace.invitation_draft_sessions.create!(creation_key: "c" * 32,
      title: "Own saved task", goal: "Private synthetic goal not for list", locale: "en")
    foreign = @other.owner_workspace.invitation_draft_sessions.create!(creation_key: "d" * 32,
      title: "Foreign saved task", goal: "Foreign synthetic goal", locale: "en")
    login(@owner)
    assert_no_difference ["AiSpendEntry.count", "ClientRequestInvitation.count", "ProjectIntake.count"] do
      [owner_invitation_history_path, workspace_path, admin_project_intakes_path].each do |path|
        get path
        assert_response :success
        assert_select "[data-invitation-draft-id='#{mine.id}'] a[href='#{owner_invitation_composer_path(draft_id: mine.id)}']", count: 1
        assert_select "[data-invitation-draft-id='#{foreign.id}']", count: 0
        assert_not_includes response.body, mine.goal
        assert_not_includes response.body, foreign.title
        if path == workspace_path
          assert_equal "private, no-store", response.headers["Cache-Control"]
          assert_equal "noindex, nofollow", response.headers["X-Robots-Tag"]
        else
          assert_equal "no-store", response.headers["Cache-Control"]
        end
      end
      get owner_invitation_drafts_path
      assert_equal [mine.id], data.map { |row| row.fetch("id") }
      assert data.first.fetch("created_at_label").present?
      assert data.first.fetch("updated_at_label").present?
      delete sign_out_path
      login(@other)
      get owner_invitation_history_path
      assert_response :success
      assert_select "[data-invitation-draft-id='#{mine.id}']", count: 0
      assert_select "[data-invitation-draft-id='#{foreign.id}']", count: 1
      delete sign_out_path
      login(@client)
      get owner_invitation_history_path
      assert_response :unauthorized
      delete sign_out_path
      get owner_invitation_history_path
      assert_response :unauthorized
      login(@owner)
      ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "false"
      get owner_invitation_history_path
      assert_response :not_found
      get workspace_path
      assert_select "[data-invitation-draft-id]", count: 0
    end
  end

  test "explicit discovery persists question cards, duplicate start is free, autosave rejects stale and invalid answers" do
    login(@owner)
    post owner_invitation_drafts_path, params: attributes, as: :json
    id, revision = data.values_at("id", "revision")
    assert_no_difference "AiSpendEntry.count" do
      post discover_owner_invitation_draft_path(id), params: { paid_consent: false, revision: revision }, as: :json
      assert_response :unprocessable_entity
    end
    calls = 0
    result = { questions: [{ id: "Q-1", text: "What fails?", options: ["Save", "Validate"], multiple: false }] }
    fake = Struct.new(:code, :body).new("200", JSON.generate(
      status: "completed", id: "test-session-discovery",
      output: [{ type: "message", content: [{ type: "output_text", text: JSON.generate(result) }] }],
      usage: { input_tokens: 100, output_tokens: 80, cost_in_usd_ticks: 100_000 }
    ))
    http = Object.new
    http.define_singleton_method(:request) { |_request| fake }
    network = ->(*_args, **_kwargs, &block) { calls += 1; block.call(http) }
    OwnerIntelligence::Grok.stub(:enabled?, true) do
      Net::HTTP.stub(:start, network) do
        assert_difference("AiSpendEntry.count", 1) do
          2.times do
            post discover_owner_invitation_draft_path(id), params: { paid_consent: true, revision: revision }, as: :json
            assert_response :success
            assert_equal "questions", data.fetch("state")
          end
        end
      end
    end
    assert_equal 1, calls
    get owner_invitation_draft_path(id)
    revision = data.fetch("revision")
    assert data.fetch("questions").first.fetch("allow_unknown")
    assert data.fetch("questions").first.fetch("allow_custom")
    answer = { selected: [], custom: "", unknown: true }
    patch answer_owner_invitation_draft_path(id), params: {
      revision: revision, question_id: "Q-1", answer: answer.merge(selected: ["Save"])
    }, as: :json
    assert_response :unprocessable_entity
    patch answer_owner_invitation_draft_path(id), params: {
      revision: revision, question_id: "Q-1", answer: answer
    }, as: :json
    assert_response :success
    assert_equal "ready", data.fetch("state")
    assert data.fetch("answers").fetch("Q-1").fetch("unknown")
    patch answer_owner_invitation_draft_path(id), params: {
      revision: revision, question_id: "Q-1", answer: { selected: ["Save"], custom: "", unknown: false }
    }, as: :json
    assert_response :conflict
    get owner_invitation_draft_path(id)
    assert data.fetch("answers").fetch("Q-1").fetch("unknown")
    patch answer_owner_invitation_draft_path(id), params: {
      revision: data.fetch("revision"), question_id: "Q-1", answer: { selected: [], custom: "Needs client clarification", unknown: false }
    }, as: :json
    assert_response :success
    assert_equal "Needs client clarification", data.fetch("answers").fetch("Q-1").fetch("custom")
    assert_equal 1, AiSpendEntry.count
    assert_equal 0, ClientRequestInvitation.count
  end

  test "unavailable provider preserves task and does not automatically retry" do
    login(@owner)
    post owner_invitation_drafts_path, params: attributes, as: :json
    id, revision = data.values_at("id", "revision")
    OwnerIntelligence::Grok.stub(:enabled?, false) do
      assert_no_difference "AiSpendEntry.count" do
        post discover_owner_invitation_draft_path(id), params: { paid_consent: true, revision: revision }, as: :json
        assert_response :service_unavailable
        assert_equal "failed", data.fetch("state")
        post discover_owner_invitation_draft_path(id), params: { paid_consent: true, revision: revision }, as: :json
        assert_response :success
        assert_equal "failed", data.fetch("state")
      end
    end
    get owner_invitation_draft_path(id)
    assert_equal attributes.fetch(:goal), data.fetch("goal")
    ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "false"
    get owner_invitation_draft_path(id)
    assert_response :not_found
  end

  test "one explicit followup keeps earlier answers and filters repeated questions" do
    login(@owner)
    post owner_invitation_drafts_path, params: attributes, as: :json
    id, revision = data.values_at("id", "revision")
    calls = []
    cards = [
      [{ id: "Q-100", text: "What fails?", options: ["Save", "Validate"], multiple: false }],
      [{ id: "Q-100", text: "What fails?", options: ["Save", "Validate"], multiple: false },
       { id: "Q-1", text: "Which framework?", options: ["Turbo", "Other"], multiple: false }]
    ]
    http = Object.new
    http.define_singleton_method(:request) do |request|
      calls << JSON.parse(request.body)
      Struct.new(:code, :body).new("200", JSON.generate(
        status: "completed", id: "followup-#{calls.size}",
        output: [{ type: "message", content: [{ type: "output_text", text: JSON.generate(questions: cards.fetch(calls.size - 1)) }] }],
        usage: { input_tokens: 100, output_tokens: 80, cost_in_usd_ticks: 100_000 }
      ))
    end
    network = ->(*_args, **_kwargs, &block) { block.call(http) }
    OwnerIntelligence::Grok.stub(:enabled?, true) do
      Net::HTTP.stub(:start, network) do
        post discover_owner_invitation_draft_path(id), params: { paid_consent: true, revision: revision }, as: :json
        assert_response :success
        patch answer_owner_invitation_draft_path(id), params: {
          revision: data.fetch("revision"), question_id: "Q-100",
          answer: { selected: [], custom: "", unknown: true }
        }, as: :json
        assert_response :success
        revision = data.fetch("revision")
        post followup_owner_invitation_draft_path(id), params: { paid_consent: false, revision: revision }, as: :json
        assert_response :unprocessable_entity
        post followup_owner_invitation_draft_path(id), params: { paid_consent: true, revision: revision }, as: :json
        assert_response :success
        assert_equal 2, data.fetch("discovery_round")
        assert_equal ["Q-100", "Q-1"], data.fetch("questions").map { |q| q.fetch("id") }
        assert data.fetch("answers").fetch("Q-100").fetch("unknown")
        assert_equal "questions", data.fetch("state")
        post followup_owner_invitation_draft_path(id), params: { paid_consent: true, revision: revision }, as: :json
        assert_response :success
      end
    end
    assert_equal 2, calls.size
    input = JSON.parse(calls.last.fetch("input").last.fetch("content"))
    assert input.fetch("previous_questions_and_answers").first.fetch("answer").fetch("unknown")
    assert_equal 2, AiSpendEntry.count
  end

  test "recover attaches only the exact settled ledger result without provider or new spend" do
    login(@owner)
    post owner_invitation_drafts_path, params: attributes, as: :json
    draft = @workspace.invitation_draft_sessions.find(data.fetch("id"))
    assert draft.begin_discovery!(revision: draft.lock_version)
    digest = "b" * 64
    draft.bind_discovery!(digest)
    entry = AiSpendEntry.create!(professional_profile: @profile, operation: InvitationDraft::Discovery::VERSION,
      model: "grok-test", request_digest: digest, reserved_ticks: 100_000, status: "reserved")
    assert_no_difference "AiSpendEntry.count" do
      post recover_owner_invitation_draft_path(draft), as: :json
      assert_response :success
      assert_equal "generating", data.fetch("state")
      AiSpendLedger.settle!(entry: entry, response: { "usage" => { "cost_in_usd_ticks" => 100_000 } },
        result: { "locale" => "ru", "questions" => [{ "id" => "Q-1", "text" => "What fails?",
          "options" => ["Save", "Validate"], "multiple" => false }] })
      Net::HTTP.stub(:start, ->(*) { flunk "recovery must not call provider" }) do
        2.times do
          post recover_owner_invitation_draft_path(draft), as: :json
          assert_response :success
          assert_equal "questions", data.fetch("state")
        end
      end
    end
    assert_equal entry.id, draft.reload.discovery_entry_id
    assert_nil draft.pending_request_digest
    delete sign_out_path
    login(@other)
    post recover_owner_invitation_draft_path(draft), as: :json
    assert_response :not_found
  end

  test "both draft documents are private downloads with integrity verification" do
    login(@owner)
    post owner_invitation_drafts_path, params: attributes, as: :json
    draft = @workspace.invitation_draft_sessions.find(data.fetch("id"))
    draft.update!(state: "ready")
    context = InvitationDraft::Context.new(owner: @owner, workspace: @workspace, allow_private_classifications: true)
    row = InvitationDraft::RevisionWriter.persist!(draft: draft, revision: draft.lock_version, context: context,
      payload: { "title" => draft.title, "blocks" => [{ "id" => "R-1", "section" => "objective",
        "status" => "proposed", "human" => "Repair form", "technical" => "Check Rails controller",
        "evidence_ids" => context.evidence_ids.take(1) }] })

    assert_no_difference ["AiSpendEntry.count", "ClientRequestInvitation.count", "InvitationDraftRevision.count"] do
      get revisions_owner_invitation_draft_path(draft)
      assert_response :success
      assert_equal [1], data.fetch("revisions").map { |entry| entry.fetch("number") }
      assert_equal row.package_digest, data.fetch("revisions").first.fetch("package_digest")
      %w[client owner].each do |audience|
        get document_owner_invitation_draft_path(draft, number: 1, audience: audience)
        assert_response :success
        assert_equal row.document_for(audience), response.body
        assert_equal "text/plain", response.media_type
        assert_includes response.headers["Content-Disposition"], "invitation-v1-#{audience}.md"
        assert_equal "no-store", response.headers["Cache-Control"]
        assert_equal "nosniff", response.headers["X-Content-Type-Options"]
      end
      get document_owner_invitation_draft_path(draft, number: 1, audience: "other")
      assert_response :not_found
      get document_owner_invitation_draft_path(draft, number: 2, audience: "client")
      assert_response :not_found
      # Simulate a damaged stored file at SQL level; ordinary application writes are forbidden.
      InvitationDraftRevision.where(id: row.id).update_all(client_document: "damaged")
      get document_owner_invitation_draft_path(draft, number: 1, audience: "client")
      assert_response :conflict
      delete sign_out_path
      login(@other)
      get revisions_owner_invitation_draft_path(draft)
      assert_response :not_found
      get document_owner_invitation_draft_path(draft, number: 1, audience: "owner")
      assert_response :not_found
      delete sign_out_path
      login(@client)
      get document_owner_invitation_draft_path(draft, number: 1, audience: "client")
      assert_response :unauthorized
      delete sign_out_path
      get document_owner_invitation_draft_path(draft, number: 1, audience: "client")
      assert_response :unauthorized
    end
  end

  test "compose and recovery remain owner private and require explicit authorization" do
    login(@owner)
    post owner_invitation_drafts_path, params: attributes, as: :json
    id = data.fetch("id")
    revision = data.fetch("revision")
    assert_no_difference ["AiSpendEntry.count", "InvitationDraftRevision.count"] do
      post compose_owner_invitation_draft_path(id), params: { revision: revision, paid_consent: false }, as: :json
      assert_response :unprocessable_entity
      post recover_composition_owner_invitation_draft_path(id), as: :json
      assert_response :accepted
      delete sign_out_path
      login(@other)
      post compose_owner_invitation_draft_path(id), params: { revision: revision, paid_consent: true }, as: :json
      assert_response :not_found
      post recover_composition_owner_invitation_draft_path(id), as: :json
      assert_response :not_found
      get preview_owner_invitation_draft_path(id, number: 1)
      assert_response :not_found
      delete sign_out_path
      login(@client)
      get preview_owner_invitation_draft_path(id, number: 1)
      assert_response :unauthorized
    end
  end

  test "owner can preview exact paired documents as private JSON" do
    login(@owner)
    post owner_invitation_drafts_path, params: attributes, as: :json
    draft = @workspace.invitation_draft_sessions.find(data.fetch("id"))
    draft.update!(state: "ready")
    context = InvitationDraft::Context.new(owner: @owner, workspace: @workspace, allow_private_classifications: true)
    row = InvitationDraft::RevisionWriter.persist!(draft: draft, revision: draft.lock_version, context: context,
      payload: { "title" => draft.title, "blocks" => [{ "id" => "R-1", "section" => "objective",
        "status" => "proposed", "human" => "Repair form", "technical" => "Check Rails controller",
        "evidence_ids" => context.evidence_ids.take(1) }] })
    get preview_owner_invitation_draft_path(draft, number: row.number)
    assert_response :success
    assert_equal row.document_for("client"), data.fetch("documents").fetch("client")
    assert_equal row.document_for("owner"), data.fetch("documents").fetch("owner")
    assert_equal "rails_bugfix", data.fetch("delivery_defaults").fetch("project_type")
    assert_nil data.fetch("delivery_defaults").fetch("recipient_email")
    assert_equal row.package_digest, data.fetch("presentation").fetch("digest")
    assert_equal row.package.fetch("title"), data.fetch("presentation").fetch("title")
    assert_equal row.package.fetch("blocks").map { |block| block.fetch("human") }, data.fetch("presentation").fetch("blocks").map { |block| block.fetch("human") }
    assert_equal "no-store", response.headers["Cache-Control"]
  end

  test "refinement endpoints require owner scope and explicit consent" do
    login(@owner)
    post owner_invitation_drafts_path, params: attributes, as: :json
    id = data.fetch("id")
    revision = data.fetch("revision")
    assert_no_difference ["AiSpendEntry.count", "InvitationDraftRevision.count"] do
      post refine_owner_invitation_draft_path(id), params: { paid_consent: false }, as: :json
      assert_response :unprocessable_entity
      post refinement_candidate_owner_invitation_draft_path(id), as: :json
      assert_response :accepted
      post apply_refinement_owner_invitation_draft_path(id), params: { revision: revision, candidate_digest: "f" * 64 }, as: :json
      assert_response :conflict
      delete sign_out_path
      login(@other)
      %i[refine refinement_candidate apply_refinement discard_refinement].each do |action|
        post public_send("#{action}_owner_invitation_draft_path", id), as: :json
        assert_response :not_found
      end
      delete sign_out_path
      login(@client)
      post refinement_candidate_owner_invitation_draft_path(id), as: :json
      assert_response :unauthorized
    end
  end

  test "session budget authorization is private, explicit, expiring and never spends by itself" do
    login(@owner)
    post owner_invitation_drafts_path, params: attributes, as: :json
    id = data.fetch("id")
    revision = data.fetch("revision")
    assert_no_difference "AiSpendEntry.count" do
      post authorize_ai_owner_invitation_draft_path(id), params: { revision: revision, limit_cents: 50, paid_consent: false }, as: :json
      assert_response :unprocessable_entity
      post authorize_ai_owner_invitation_draft_path(id), params: { revision: revision, limit_cents: 100, paid_consent: true }, as: :json
      assert_response :unprocessable_entity
      post authorize_ai_owner_invitation_draft_path(id), params: { revision: revision, limit_cents: 30, paid_consent: true }, as: :json
      assert_response :success
      assert data.fetch("ai_budget").fetch("authorized")
      assert_equal 3_000_000_000, data.fetch("ai_budget").fetch("remaining_ticks")
      revision = data.fetch("revision")
      get owner_invitation_draft_path(id)
      assert_response :success
      assert data.fetch("ai_budget").fetch("authorized")
      post revoke_ai_owner_invitation_draft_path(id), params: { revision: revision }, as: :json
      assert_response :success
      refute data.fetch("ai_budget").fetch("authorized")
      post discover_owner_invitation_draft_path(id), params: { revision: data.fetch("revision") }, as: :json
      assert_response :unprocessable_entity
      delete sign_out_path
      login(@other)
      post authorize_ai_owner_invitation_draft_path(id), params: { revision: revision, limit_cents: 50, paid_consent: true }, as: :json
      assert_response :not_found
    end
  end

  test "one session approval covers discovery and composition, and exhaustion preserves draft" do
    login(@owner)
    post owner_invitation_drafts_path, params: attributes, as: :json
    id = data.fetch("id")
    post authorize_ai_owner_invitation_draft_path(id), params: {
      revision: data.fetch("revision"), limit_cents: 10, paid_consent: true
    }, as: :json
    assert_response :success
    calls = []
    package = { "title" => "Repair Rails form", "blocks" => [
      { "id" => "R-1", "section" => "objective", "status" => "proposed",
        "human" => "Restore form", "technical" => "Check Rails controller", "evidence_ids" => [] }] }
    handler = lambda do |request|
      calls << JSON.parse(request.body)
      result = calls.size == 1 ? { "questions" => [] } : package
      Struct.new(:code, :body).new("200", JSON.generate(
        status: "completed", id: "session-budget-#{calls.size}",
        output: [{ type: "message", content: [{ type: "output_text", text: JSON.generate(result) }] }],
        usage: { input_tokens: 100, output_tokens: 80, cost_in_usd_ticks: 1_000_000_000 }
      ))
    end
    http = Object.new
    http.define_singleton_method(:request) { |request| handler.call(request) }
    network = ->(*_args, **_kwargs, &block) { block.call(http) }
    OwnerIntelligence::Grok.stub(:enabled?, true) do
      Net::HTTP.stub(:start, network) do
        post discover_owner_invitation_draft_path(id), params: { revision: data.fetch("revision") }, as: :json
        assert_response :success
        assert_equal "ready", data.fetch("state")
        assert_equal 0, data.fetch("ai_budget").fetch("remaining_ticks")
        assert_no_difference ["AiSpendEntry.count", "InvitationDraftRevision.count"] do
          post compose_owner_invitation_draft_path(id), params: { revision: data.fetch("revision") }, as: :json
          assert_response :service_unavailable
          assert_equal "budget_blocked", data.fetch("draft").fetch("composition_status")
        end
        assert_equal 1, calls.size
        post authorize_ai_owner_invitation_draft_path(id), params: {
          revision: data.fetch("draft").fetch("revision"), limit_cents: 20, paid_consent: true
        }, as: :json
        assert_response :success
        assert_difference ["AiSpendEntry.count", "InvitationDraftRevision.count"], 1 do
          post compose_owner_invitation_draft_path(id), params: { revision: data.fetch("revision") }, as: :json
          assert_response :success
        end
        assert_equal 2, calls.size
        assert_equal 0, data.fetch("draft").fetch("ai_budget").fetch("remaining_ticks")
      end
    end
    assert_equal 2, @workspace.invitation_draft_sessions.find(id).ai_spend_entries.count
  end

  test "composer page is local owner-only and does not generate or spend on GET" do
    assert_no_difference ["AiSpendEntry.count", "InvitationDraftSession.count", "InvitationDraftRevision.count"] do
      get owner_invitation_composer_path
      assert_response :unauthorized
      login(@client)
      get owner_invitation_composer_path
      assert_response :unauthorized
      delete sign_out_path
      login(@owner)
      get owner_invitation_composer_path
      assert_response :success
      assert_select "[data-controller='wa-invitation-workspace']", count: 1
      assert_select "meta[name='turbo-cache-control'][content='no-cache']", count: 1
      assert_select "input[name='demo_consent']", count: 0
      assert_equal "no-store", response.headers["Cache-Control"]
      ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "false"
      get owner_invitation_composer_path
      assert_response :not_found
    end
  end

  test "guided selection creates a server-derived task without manual text and rejects forged choices" do
    login(@owner)
    catalog = InvitationDraft::Selection.new(owner: @owner, workspace: @workspace).catalog(locale: "ru")
    category = catalog.fetch(:categories).find { |row| row.fetch(:label) == "Ruby on Rails" }
    selection = { catalog_digest: catalog.fetch(:digest), category_id: category.fetch(:id),
      operations: ["forms", "tests"], scope: "single", situation: "existing", notes: "", title: "" }
    input = { creation_key: "c" * 32, locale: "ru", selection: selection }
    assert_no_difference "AiSpendEntry.count" do
      assert_difference "InvitationDraftSession.count", 1 do
        post owner_invitation_drafts_path, params: input, as: :json
        assert_response :created
        assert_includes data.fetch("title"), "Ruby on Rails"
        assert_includes data.fetch("goal"), "CRUD"
        assert_equal "owner_proposed_not_client_confirmed", data.fetch("selection_seed").fetch("status")
        assert_equal ["forms", "tests"], data.fetch("selection_seed").fetch("operations")
        post owner_invitation_drafts_path, params: input, as: :json
        assert_response :created
      end
      assert_no_difference "InvitationDraftSession.count" do
        post owner_invitation_drafts_path, params: input.merge(selection: selection.merge(category_id: "CAP-99999999")), as: :json
        assert_response :unprocessable_entity
        post owner_invitation_drafts_path, params: input.merge(selection: selection.merge(operations: ["new_site"])), as: :json
        assert_response :unprocessable_entity
        post owner_invitation_drafts_path, params: input.merge(selection: selection.merge(catalog_digest: "f" * 64)), as: :json
        assert_response :unprocessable_entity
      end
      delete sign_out_path
      login(@other)
      post owner_invitation_drafts_path, params: input, as: :json
      assert_response :unprocessable_entity
    end
  end

  test "multi selection private JSON creation persists all bound facets and rejects conflicting replay" do
    login(@owner)
    catalog = InvitationDraft::Selection.new(owner: @owner, workspace: @workspace).catalog(locale: "en")
    rails = catalog.fetch(:categories).find { |row| row.fetch(:label) == "Ruby on Rails" }
    react = catalog.fetch(:categories).find { |row| row.fetch(:label) == "React" }
    items = [
      { category_id: rails.fetch(:id), operations: %w[repair tests], scopes: %w[single several], situation: "existing",
        action_details: { repair: { scope: "single" }, tests: { situation: "unknown" } } },
      { category_id: react.fetch(:id), operations: ["responsive"], scopes: ["project"], situation: "new" }
    ]
    selection = { catalog_digest: catalog.fetch(:digest), items: items, notes: "" }
    input = { creation_key: "d" * 32, locale: "ru", selection: selection }
    assert_no_difference "AiSpendEntry.count" do
      assert_difference "InvitationDraftSession.count", 1 do
        post owner_invitation_drafts_path, params: input, as: :json
        assert_response :created
        id = data.fetch("id")
        assert_equal "selection_v2", data.fetch("selection_seed").fetch("version")
        assert_equal 2, data.fetch("selection_seed").fetch("items").length
        assert_equal "Доработка веб-приложения", data.fetch("title")
        assert_equal "Исправление ошибок · Адаптивный интерфейс · Тестирование приложения", data.fetch("display_title")
        projection = data.fetch("action_detail_projection")
        assert_equal 1, projection.size
        assert_equal 2, projection.first.fetch("actions").size
        assert_nil projection.first.fetch("actions").first.fetch("situation")
        assert_nil projection.first.fetch("actions").last.fetch("scope")
        draft = @workspace.invitation_draft_sessions.find(id)
        legacy_title = "Ruby on Rails + React — old generated title"
        draft.update!(title: legacy_title)
        post owner_invitation_drafts_path, params: input.merge(selection: selection.merge(items: items.reverse)), as: :json
        assert_response :created
        assert_equal id, data.fetch("id")
        assert_equal legacy_title, data.fetch("title")
        assert_equal "Исправление ошибок · Адаптивный интерфейс · Тестирование приложения", data.fetch("display_title")
        assert_equal legacy_title, draft.reload.title
        post owner_invitation_drafts_path, params: input.merge(selection: selection.merge(items: items.take(1))), as: :json
        assert_response :conflict
        changed = items.first.merge(action_details: { repair: { scope: "project" } })
        post owner_invitation_drafts_path, params: input.merge(selection: selection.merge(items: [changed, items.last])), as: :json
        assert_response :conflict
        get owner_invitation_draft_path(id)
        assert_response :success
        assert_equal 2, data.fetch("selection_seed").fetch("items").length
        assert_equal projection, data.fetch("action_detail_projection")
      end
      delete sign_out_path
      login(@other)
      post owner_invitation_drafts_path, params: input, as: :json
      assert_response :unprocessable_entity
    end
  end


  test "unstarted structured draft edit preserves identity and budget, rejects stale edits and revokes consent" do
    login(@owner)
    catalog = InvitationDraft::Selection.new(owner: @owner, workspace: @workspace).catalog(locale: "en")
    rails = catalog.fetch(:categories).find { |row| row.fetch(:label) == "Ruby on Rails" }
    item = { category_id: rails.fetch(:id), operations: %w[repair tests], scopes: ["several"], situation: "existing",
      action_details: { repair: { focus: "errors" }, tests: { focus: "system" } } }
    selection = { catalog_digest: catalog.fetch(:digest), items: [item], notes: "Synthetic original note" }
    input = { creation_key: "e" * 32, locale: "en", selection: selection }
    assert_no_difference ["AiSpendEntry.count", "InvitationDraftRevision.count", "ClientRequestInvitation.count", "ProjectIntake.count"] do
      post owner_invitation_drafts_path, params: input, as: :json
      assert_response :created
      id, revision = data.values_at("id", "revision")
      assert data.fetch("selection_editable")
      draft = @workspace.invitation_draft_sessions.find(id)
      post authorize_ai_owner_invitation_draft_path(id), params: { revision: revision, limit_cents: 20, paid_consent: true }, as: :json
      assert_response :success
      revision = data.fetch("revision")
      assert data.fetch("ai_budget").fetch("authorized")
      assert_no_difference "InvitationDraftSession.count" do
        patch update_selection_owner_invitation_draft_path(id), params: { revision: revision, locale: "en", selection: selection }, as: :json
        assert_response :success
        assert_equal revision, data.fetch("revision")
        assert data.fetch("ai_budget").fetch("authorized")

        changed = selection.merge(notes: "Synthetic changed note", items: [item.merge(operations: ["tests"],
          action_details: { tests: { scope: "single", focus: "unit" } })])
        patch update_selection_owner_invitation_draft_path(id), params: { revision: revision, locale: "en", selection: changed }, as: :json
        assert_response :success
        assert_equal id, data.fetch("id")
        assert_operator data.fetch("revision"), :>, revision
        assert_equal "Synthetic changed note", data.fetch("selection_seed").fetch("notes")
        assert_equal ["tests"], data.fetch("selection_seed").fetch("items").first.fetch("operations")
        assert_equal "Unit tests", data.fetch("action_detail_projection").first.fetch("actions").first.fetch("focus")
        assert_equal 20 * (AiSpendLedger::USD_TICKS / 100), data.fetch("ai_budget").fetch("limit_ticks")
        refute data.fetch("ai_budget").fetch("authorized")
        assert_equal "e" * 32, draft.reload.creation_key
        assert_equal "draft", draft.state
        current = data.fetch("revision")
        patch update_selection_owner_invitation_draft_path(id), params: { revision: revision, locale: "en", selection: selection }, as: :json
        assert_response :conflict
        patch update_selection_owner_invitation_draft_path(id), params: { revision: current, locale: "en",
          selection: changed.merge(items: [item.merge(action_details: { repair: { focus: "unit" } })]) }, as: :json
        assert_response :unprocessable_entity
        get owner_invitation_draft_path(id)
        assert_equal "Synthetic changed note", data.fetch("selection_seed").fetch("notes")

        # Historical catalog mismatch must not silently rebind saved sources.
        original_seed = draft.reload.selection_seed
        draft.update!(selection_seed: original_seed.merge("catalog_digest" => "f" * 64))
        patch update_selection_owner_invitation_draft_path(id), params: { revision: draft.lock_version, locale: "en", selection: changed }, as: :json
        assert_response :conflict
        draft.update!(selection_seed: original_seed, state: "failed")
        patch update_selection_owner_invitation_draft_path(id), params: { revision: draft.lock_version, locale: "en", selection: changed }, as: :json
        assert_response :conflict
        get owner_invitation_draft_path(id)
        refute data.fetch("selection_editable")
        assert_equal original_seed, draft.reload.selection_seed
      end
      delete sign_out_path
      login(@other)
      patch update_selection_owner_invitation_draft_path(id), params: {}, as: :json
      assert_response :not_found
      delete sign_out_path
      login(@client)
      patch update_selection_owner_invitation_draft_path(id), params: {}, as: :json
      assert_response :unauthorized
    end
  end

  test "private card notes are explicit, versioned and never enter approved documents or other roles" do
    draft = @workspace.invitation_draft_sessions.create!(
      creation_key: SecureRandom.hex(16), title: "Synthetic booking review", goal: "Resolve concurrent booking duplicates",
      locale: "en", state: "ready")
    context = InvitationDraft::Context.new(owner: @owner, workspace: @workspace, allow_private_classifications: true)
    payload = { "title" => draft.title, "blocks" => [
      { "id" => "R-1", "section" => "scope", "status" => "proposed",
        "human" => "Repair booking form", "technical" => "Reproduce duplicate bookings", "evidence_ids" => [] },
      { "id" => "R-2", "section" => "acceptance", "status" => "proposed",
        "human" => "Verify booking behavior", "technical" => "Check concurrency", "evidence_ids" => [] }
    ] }
    row = InvitationDraft::RevisionWriter.persist!(draft: draft, revision: draft.lock_version, context: context, payload: payload)
    path = private_notes_owner_invitation_draft_path(draft, number: row.number)
    input = { package_digest: row.package_digest, requirement_id: "R-1", base_version: 0,
      private_note: "Private synthetic owner note" }
    original = row.attributes
    draft_original = draft.reload.attributes
    assert_no_difference ["InvitationDraftNoteRevision.count", "AiSpendEntry.count", "ClientRequestInvitation.count"] do
      get path
      assert_response :unauthorized
      patch path, params: input, as: :json
      assert_response :unauthorized
      login(@other)
      get path
      assert_response :not_found
      patch path, params: input, as: :json
      assert_response :not_found
      delete sign_out_path
      login(@client)
      get path
      assert_response :unauthorized
      patch path, params: input, as: :json
      assert_response :unauthorized
      delete sign_out_path
      login(@owner)
      get path
      assert_response :success
      assert_equal({}, data.fetch("notes"))
      assert_equal true, data.fetch("editable")
      assert_equal "no-store", response.headers["Cache-Control"]
      patch path, params: input.merge(requirement_id: "R-999"), as: :json
      assert_response :unprocessable_entity
      patch path, params: input.merge(private_note: "x" * 201), as: :json
      assert_response :unprocessable_entity
      patch path, params: input.merge(package_digest: "f" * 64), as: :json
      assert_response :conflict
    end

    assert_difference "InvitationDraftNoteRevision.count", 1 do
      patch path, params: input, as: :json
      assert_response :success
      assert_equal 1, data.fetch("notes").fetch("R-1").fetch("version")
    end
    assert_no_difference "InvitationDraftNoteRevision.count" do
      patch path, params: input, as: :json
      assert_response :conflict
      patch path, params: input.merge(base_version: 1), as: :json
      assert_response :success
    end
    assert_difference "InvitationDraftNoteRevision.count", 2 do
      patch path, params: input.merge(base_version: 1, private_note: "Changed private note"), as: :json
      assert_response :success
      patch path, params: input.merge(requirement_id: "R-2", private_note: "Acceptance note"), as: :json
      assert_response :success
    end
    get path
    assert_equal "Changed private note", data.fetch("notes").fetch("R-1").fetch("note")
    assert_equal "Acceptance note", data.fetch("notes").fetch("R-2").fetch("note")
    assert_equal 2, data.fetch("notes").fetch("R-1").fetch("version")
    assert_difference "InvitationDraftNoteRevision.count", 1 do
      patch path, params: input.merge(base_version: 2, private_note: ""), as: :json
      assert_response :success
      assert_equal "", data.fetch("notes").fetch("R-1").fetch("note")
      assert_equal 3, data.fetch("notes").fetch("R-1").fetch("version")
    end
    assert_equal ["Private synthetic owner note", "Changed private note", ""],
      InvitationDraftNoteRevision.where(invitation_draft_revision: row, requirement_id: "R-1").order(:version).pluck(:note)
    assert_equal original, row.reload.attributes
    assert_equal draft_original, draft.reload.attributes
    get preview_owner_invitation_draft_path(draft, number: row.number)
    assert_response :success
    refute_includes response.body, "Acceptance note"
    get owner_invitation_draft_path(draft, ai_context: 1)
    assert_response :success
    refute_includes response.body, "Acceptance note"
    assert_equal 0, draft.ai_spend_entries.count

    revised_payload = Marshal.load(Marshal.dump(payload))
    revised_payload.fetch("blocks").first["technical"] = "Reproduce concurrent duplicate submissions"
    latest = InvitationDraft::RevisionWriter.persist!(draft: draft, revision: draft.reload.lock_version,
      context: context, payload: revised_payload)
    get path
    assert_response :success
    assert_equal false, data.fetch("editable")
    patch path, params: input.merge(base_version: 3, private_note: "Stale write"), as: :json
    assert_response :conflict
    get private_notes_owner_invitation_draft_path(draft, number: latest.number)
    assert_response :success
    assert_equal({}, data.fetch("notes"))
  end

  private

  def attributes
    { creation_key: "a" * 32, title: "Repair Rails form", goal: "Restore correct form submission", locale: "ru" }
  end

  def data
    JSON.parse(response.body)
  end

  def login(user)
    post account_session_path, params: { email: user.email, password: PASSWORD }
    assert_redirected_to(user.role == "client" ? client_home_path : workspace_path)
  end
end
