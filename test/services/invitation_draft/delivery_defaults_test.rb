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
    row = Struct.new(:package).new({ "title" => "Repair Rails form",
      "blocks" => [{ "section" => "objective", "status" => "proposed",
        "human" => "Repair Rails form. Recipient email: example@example.test", "technical" => "Inspect validation" }] })
    assert_equal({ recipient_email: nil, project_type: "rails_bugfix" },
      InvitationDraft::DeliveryDefaults.call(draft: draft, row: row))
    row.package["blocks"].first["human"] = "Repair Rails form and API integration"
    assert_nil InvitationDraft::DeliveryDefaults.call(draft: draft, row: row).fetch(:project_type)
  end

  test "legacy booking repair ignores excluded work and explicit no redesign constraint" do
    draft = Struct.new(:selection_seed, :goal).new({}, "Исправить дубли бронирований")
    row = Struct.new(:package).new({ "title" => "Онлайн-запись — исправление дублей",
      "blocks" => [
        { "section" => "objective", "status" => "proposed", "human" => "Исправить запись без редизайна", "technical" => "Rails PostgreSQL" },
        { "section" => "exclusions", "status" => "excluded", "human" => "Редизайн сайта, новый сайт, API integration", "technical" => "Не входят в заказ" }
      ] })
    assert_equal "rails_bugfix", InvitationDraft::DeliveryDefaults.call(draft: draft, row: row).fetch(:project_type)
    row.package["blocks"].first["human"] = "Исправить запись и выполнить редизайн"
    assert_nil InvitationDraft::DeliveryDefaults.call(draft: draft, row: row).fetch(:project_type)
  end
end
