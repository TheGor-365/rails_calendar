require "test_helper"

class InvitationDraftProtocolTest < ActiveSupport::TestCase
  test "unknown and custom answers are available even when provider omits them" do
    result = { "questions" => [{ "id" => "Q-1", "text" => "Which result matters?",
      "options" => ["Restore", "Improve"], "multiple" => false }] }
    card = InvitationDraft::Protocol.question_cards(result).first
    assert card.fetch("allow_unknown")
    assert card.fetch("allow_custom")
    refute result.fetch("questions").first.key?("allow_unknown")
    assert_raises(ArgumentError) do
      InvitationDraft::Protocol.question_cards("questions" => result.fetch("questions") * 2)
    end
  end

  test "both documents derive from same exact package with different order" do
    payload = { "title" => "Repair form", "blocks" => [{
      "id" => "R-1", "section" => "functions", "status" => "proposed",
      "human" => "Restore form submission.", "technical" => "Inspect controller validations.",
      "evidence_ids" => ["CAP-1"]
    }] }
    package = InvitationDraft::Protocol::Package.new(payload, allowed_evidence_ids: ["CAP-1"])
    docs = package.documents(locale: :en)
    docs.each_value do |body|
      assert_includes body, package.digest
      assert_includes body, "R-1"
      assert_includes body, "Restore form submission."
      assert_includes body, "Inspect controller validations."
    end
    assert_operator docs.fetch("client").index("Restore"), :<, docs.fetch("client").index("Inspect")
    assert_operator docs.fetch("owner").index("Inspect"), :<, docs.fetch("owner").index("Restore")
    payload.fetch("blocks").first["human"] = "Changed"
    refute_includes package.documents(locale: :en).fetch("client"), "Changed"
    assert_raises(ArgumentError) do
      InvitationDraft::Protocol::Package.new(payload, allowed_evidence_ids: [])
    end
  end
  test "visual technology mentions are exact read-only projections of authorized technical text" do
    payload = { "title" => "Repair booking", "blocks" => [{
      "id" => "R-1", "section" => "functions", "status" => "proposed",
      "human" => "Repair booking; no new React interface.",
      "technical" => "Inspect Ruby on Rails/PostgreSQL, Rails and Turbo. Rails again.",
      "evidence_ids" => []
    }] }
    package = InvitationDraft::Protocol::Package.new(payload, allowed_evidence_ids: [])
    original_digest = package.digest
    original_docs = package.documents(locale: :en)
    block = package.presentation(locale: :en).fetch(:blocks).first
    assert_equal ["Ruby on Rails", "PostgreSQL", "Rails", "Turbo"], block.fetch("technology_mentions")
    assert_equal "gear", block.fetch("section_icon")
    assert_equal "proposed", block.fetch("status")
    assert_equal payload.fetch("blocks").first.fetch("technical"), block.fetch("technical")
    refute_includes block.fetch("technology_mentions"), "React"
    assert_equal original_digest, package.digest
    assert_equal original_docs, package.documents(locale: :en)
    assert_equal payload, package.payload
  end

  test "structured layout preserves original canonical text and only projects explicit meaning" do
    raw = "Воспроизвести сбой существующего Rails/PostgreSQL приложения. Версии, схема, фактический HTTP-ответ и причина пока не проверены; не предполагать конкретную ошибку в коде."
    payload = { "title" => "Repair booking", "blocks" => [{
      "id" => "R-1", "section" => "objective", "status" => "proposed",
      "human" => "Цель:\n- Восстановить запись\n- Сохранить интерфейс",
      "technical" => raw, "evidence_ids" => []
    }] }
    package = InvitationDraft::Protocol::Package.new(payload, allowed_evidence_ids: [])
    original = package.documents(locale: :ru)
    digest = package.digest
    block = package.presentation(locale: :ru).fetch(:blocks).first
    assert_equal ["paragraph", "list", "paragraph"], block.fetch("technical_parts").map { |part| part.fetch("kind") }
    assert_equal ["Версии", "схема", "фактический HTTP-ответ", "причина"], block.fetch("technical_parts").second.fetch("items")
    assert_equal "Пока не проверены", block.fetch("technical_parts").second.fetch("label")
    assert_equal "не предполагать конкретную ошибку в коде.", block.fetch("technical_parts").last.fetch("text")
    assert_equal ["heading", "list"], block.fetch("human_parts").map { |part| part.fetch("kind") }
    assert_equal [{ "kind" => "paragraph", "text" => "Check data, but do not change the schema." }],
      InvitationDraft::Protocol.presentation_parts("Check data, but do not change the schema.")
    assert_equal raw, block.fetch("technical")
    assert_equal payload, package.payload
    assert_equal digest, package.digest
    assert_equal original, package.documents(locale: :ru)
  end

  test "typed unknown decision is bound into both exact documents and rejects incompatible sources" do
    block = { "id" => "R-1", "section" => "functions", "status" => "unknown",
      "human" => "How many bookings can a slot accept?", "technical" => "Confirm capacity before implementation.",
      "evidence_ids" => [], "decision_kind" => "booking_capacity_v1" }
    payload = { "title" => "Booking repair", "blocks" => [block] }
    package = InvitationDraft::Protocol::Package.new(payload, allowed_evidence_ids: [])
    legacy = InvitationDraft::Protocol::Package.new(
      payload.merge("blocks" => [block.except("decision_kind")]), allowed_evidence_ids: [])
    refute_equal legacy.digest, package.digest
    null_payload = payload.merge("blocks" => [block.merge("decision_kind" => nil)])
    normalized = InvitationDraft::Protocol.normalize_provider_package(null_payload)
    assert_equal legacy.digest, InvitationDraft::Protocol::Package.new(normalized, allowed_evidence_ids: []).digest
    assert_nil null_payload.fetch("blocks").first.fetch("decision_kind")
    %w[en ru es hy].each do |locale|
      assert_equal InvitationDraft::DecisionCatalog.options("booking_capacity_v1").map { |option| InvitationDraft::DecisionCatalog.label(option, locale: locale) },
        package.presentation(locale: locale).fetch(:blocks).first.fetch("decision_options")
      package.documents(locale: locale).each_value do |body|
        assert_includes body, InvitationDraft::DecisionCatalog.label("single_booking", locale: locale)
        assert_includes body, InvitationDraft::DecisionCatalog.label("multiple_seats", locale: locale)
      end
      assert_equal "multiple", InvitationDraft::DecisionCatalog.mode("booking_acceptance_v1")
      assert_equal InvitationDraft::DecisionCatalog.multiple_hint(locale: locale), I18n.t("contextual_intake.multiple_hint", locale: locale)
      InvitationDraft::DecisionCatalog::KINDS.each_key do |kind|
        InvitationDraft::DecisionCatalog.options(kind).each do |option|
          assert_equal InvitationDraft::DecisionCatalog.label(option, locale: locale),
            I18n.t("contextual_intake.options.#{option}", locale: locale)
        end
      end
    end
    assert_raises(ArgumentError) do
      InvitationDraft::Protocol::Package.new(payload.merge("blocks" => [block.merge("status" => "known")]), allowed_evidence_ids: [])
    end
    assert_raises(ArgumentError) do
      InvitationDraft::Protocol::Package.new(payload.merge("blocks" => [block.merge("decision_kind" => "arbitrary")]), allowed_evidence_ids: [])
    end
    assert_raises(ArgumentError) do
      InvitationDraft::Protocol::Package.new(payload.merge("blocks" => [block.merge("section" => "exclusions")]), allowed_evidence_ids: [])
    end
  end
  test "conditional seat limit requires an earlier typed capacity parent and binds condition into both documents" do
    parent = { "id" => "R-1", "section" => "functions", "status" => "unknown",
      "human" => "How many bookings per slot?", "technical" => "Clarify capacity.",
      "evidence_ids" => [], "decision_kind" => "booking_capacity_v1" }
    child = parent.merge("id" => "R-2", "human" => "How is the limit determined?",
      "decision_kind" => "booking_seat_limit_v1", "depends_on" => "R-1")
    build = ->(blocks) { InvitationDraft::Protocol::Package.new({ "title" => "Booking", "blocks" => blocks }, allowed_evidence_ids: []) }
    package = build.call([parent, child])
    %w[en ru es hy].each do |locale|
      hint = InvitationDraft::DecisionCatalog.conditional_hint("R-1", locale: locale)
      assert_equal hint, package.presentation(locale: locale).fetch(:blocks).last.fetch("decision_hint")
      package.documents(locale: locale).each_value { |body| assert_includes body, hint }
    end
    [[child], [child, parent], [parent, child.except("depends_on")],
     [parent, child.merge("depends_on" => "R-2")], [parent, child, child.merge("id" => "R-3")],
     [parent.merge("depends_on" => "R-2"), child]].each do |blocks|
      assert_raises(ArgumentError) { build.call(blocks) }
    end
  end
end
