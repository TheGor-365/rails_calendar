require "test_helper"

class InvitationDraft::DeliveryDefaultsTest < ActiveSupport::TestCase
  test "structured selection wins; ambiguous and unknown categories stay empty" do
    draft = Struct.new(:selection_seed, :goal).new({
      "version" => "selection_v2", "items" => [{
        "source" => { "domain" => "rails", "group" => "backend" },
        "operations" => ["repair"], "situation" => "existing"
      }], "notes" => ""
    }, "")
    row = Object.new
    assert_equal({ recipient_email: nil, project_type: "rails_bugfix" },
      InvitationDraft::DeliveryDefaults.call(draft: draft, row: row))
    draft.selection_seed["items"].first["operations"] << "integration"
    assert_nil InvitationDraft::DeliveryDefaults.call(draft: draft, row: row).fetch(:project_type)
    draft.selection_seed["items"].first["operations"] = ["tests"]
    assert_nil InvitationDraft::DeliveryDefaults.call(draft: draft, row: row).fetch(:project_type)
  end

  test "legacy content suggests category but never guesses recipient from generated document" do
    draft = Struct.new(:selection_seed, :goal).new({}, "Check form")
    row = Object.new
    row.define_singleton_method(:document_for) { |_| "Repair Rails form. Recipient email: example@example.test" }
    assert_equal({ recipient_email: nil, project_type: "rails_bugfix" },
      InvitationDraft::DeliveryDefaults.call(draft: draft, row: row))
    row.define_singleton_method(:document_for) { |_| "Repair Rails form and API integration" }
    assert_nil InvitationDraft::DeliveryDefaults.call(draft: draft, row: row).fetch(:project_type)
  end
end
