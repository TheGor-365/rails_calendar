require "test_helper"
require_relative "../support/owner_service_catalogue_test_data"

class OwnerDiscoveryWorkflowTest < ActionDispatch::IntegrationTest
  include OwnerServiceCatalogueTestData

  setup do
    @owner = make_test_owner("guided-owner@example.test")
    @profile = @owner.create_owner_workspace!.create_professional_profile!
    @service = OwnerIntelligence::ProfessionalDiscovery.new(owner: @owner, profile: @profile)
    @source = @service.read.fetch("source_digest")
    @service.append_round!(source_digest: @source, base_revision: 0, locale: "en", proposal: {
      "questions" => [
        { "text" => "Which work do you perform?", "options" => ["Portrait photography", "Product photography"], "multiple" => true, "source_ids" => [] },
        { "text" => "Where do you deliver?", "options" => ["Studio", "On location"], "multiple" => false, "source_ids" => [] }
      ]
    })
  end

  def login(user)
    post account_session_path, params: { email: user.email, password: OwnerServiceCatalogueTestData::PASSWORD }
    assert_response :redirect
  end

  def workflow(**args)
    owner_practice_path(workflow: "profile_discovery", **args)
  end

  def answer(**args)
    { source_digest: @source, base_revision: 1, question_id: "Q-1", option_ids: ["O-1"], note: "" }.merge(args)
  end

  test "one card, saved progress, previous answers and review are free" do
    login(@owner)
    assert_no_difference ["AiSpendEntry.count", "ProfessionalContextSnapshot.count", "OwnerInterviewAnswer.count"] do
      get workflow
      assert_response :success
      assert_select "#contextual-decision-form", count: 1
      assert_select "legend", text: "Which work do you perform?"
      assert_select "input[name='question_id'][value='Q-1']"
      assert_select "[role=progressbar][aria-valuenow='0'][aria-valuemax='2']"
      assert_difference "ProfessionalDiscoveryRevision.count", 1 do
        patch owner_discovery_answer_path, params: answer
        assert_redirected_to workflow
        assert_response :see_other
      end
      follow_redirect!
      assert_select "input[name='question_id'][value='Q-2']"
      assert_select "[role=progressbar][aria-valuenow='1']"
      get workflow(question_id: "Q-1")
      assert_select "input[value='O-1'][checked]"
      get workflow(review: 1)
      assert_select "#contextual-decision-form", count: 0
      assert_select ".wa-record-row", count: 2
    end
  end

  test "explicit stale refresh is free, history is preserved and replay denied" do
    login(@owner)
    @profile.owner_interview_answers.create!(section_key: "A", selected_options: ["other"], notes: "New source")
    stale = @service.read
    args = { source_digest: stale.fetch("source_digest"), base_revision: stale.fetch("revision") }
    assert_no_difference ["AiSpendEntry.count", "ProfessionalContextSnapshot.count"] do
      get workflow
      assert_select "form[action=?]", refresh_owner_discovery_path
      assert_select "#contextual-decision-form", count: 0
      assert_no_difference "ProfessionalDiscoveryRevision.count" do
        post refresh_owner_discovery_path, params: args
        assert_response :unprocessable_entity
      end
      assert_difference "ProfessionalDiscoveryRevision.count", 1 do
        post refresh_owner_discovery_path, params: args.merge(confirmation: "1")
        assert_redirected_to workflow
      end
      assert_no_difference "ProfessionalDiscoveryRevision.count" do
        post refresh_owner_discovery_path, params: args.merge(confirmation: "1")
        assert_redirected_to workflow
        post recover_owner_discovery_path, params: args.merge(discovery_locale: "en")
        assert_redirected_to workflow
      end
    end
    assert_equal 2, @service.read.fetch("revision")
    assert_empty @service.read.dig("plan", "questions")
    assert_equal 2, @profile.professional_discovery_revisions.first.payload.fetch("questions").size
  end

  test "invalid custom and stale or foreign requests do not change answers" do
    login(@owner)
    assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count"] do
      patch owner_discovery_answer_path, params: answer(option_ids: ["custom"])
      assert_response :unprocessable_entity
      assert_select "#contextual-decision-form[data-wa-invalid-draft='true']"
      patch owner_discovery_answer_path, params: answer(source_digest: "foreign")
      assert_redirected_to workflow
      delete sign_out_path
      client = make_test_client("guided-client@example.test")
      login(client)
      patch owner_discovery_answer_path, params: answer
      assert_redirected_to sign_in_path
      delete sign_out_path
      foreign = make_test_owner("guided-foreign@example.test")
      login(foreign)
      patch owner_discovery_answer_path, params: answer
      assert_redirected_to workflow
    end
    assert_empty @service.read.dig("plan", "answers")
  end
end
