# frozen_string_literal: true
# Local B1 draft preparation only. Run with the guarded isolated review environment.
# Never issues an invitation, claims a request, saves client answers or invokes AI.
require "digest"
require "json"

expected_db = "rc_ai45_contextual_20261205225922_41d7652e"
expected_sha = "07f4d1907bee4963e233f75de20cddb87b6bcbd0"
raise "Explicit B1 preparation confirmation required" unless ENV["RC_CONFIRM_AI45_B1_PREPARE"] == "YES"
raise "Exact CI attestation required" unless ENV["RC_VERIFIED_CI_SHA"] == expected_sha
raise "Wrong local checkout" unless Rails.root.to_s == File.join(Dir.home, "rails_calendar_ai32_rehearsal_20261201") &&
  Dir.chdir(Rails.root) { `git rev-parse HEAD`.strip == expected_sha && `git status --porcelain`.strip.empty? }
raise "Wrong review environment" unless Rails.env.development? &&
  ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] == "true" && ENV["RC_GROK_ENABLED"] == "false" &&
  ENV["DATABASE_URL"].blank? &&
  ENV["RC_LOCAL_DEV_DATABASE_URL"] == "postgresql://gor@localhost/#{expected_db}?host=%2Fvar%2Frun%2Fpostgresql" &&
  Rails.application.config.active_storage.service.to_s == "local" &&
  !OwnerIntelligence::Grok.enabled?
c = ActiveRecord::Base.connection
raise "Wrong review database" unless c.select_value("SELECT current_database()") == expected_db &&
  c.select_value("SELECT current_user") == "gor" &&
  c.select_value("SELECT inet_server_addr()").nil? &&
  c.select_value("SHOW server_version_num").to_i.between?(160000, 169999) &&
  c.select_value("SHOW port").to_s == "5432"
reference = ClientRequestInvitation.find(4)
raise "Prior submitted fixture identity mismatch" unless reference.project_intake_id == 4 &&
  reference.document_bound? && reference.submitted_at.present?
workspace = reference.workspace
owner = workspace.owner_user
raise "Wrong owner scope" unless owner&.role == "owner" && owner.owner_workspace.id == workspace.id
raise "Prior revision scope mismatch" unless reference.invitation_draft_revision.invitation_draft_session.workspace_id == workspace.id

title = "Онлайн-запись на услуги — исправление дублей бронирований"
goal = "B1: вымышленный коммерческий заказ. Действующий сайт записи на услуги, Ruby on Rails и PostgreSQL по описанию сценария. При одновременных отправках иногда возникают дубли или ошибка формы. Исправить поведение без редизайна; проверить реальные причины, правила интервалов и согласовать приёмку. Сроки и бюджет не согласованы. Реальные контакты и доступы не используются."
payload = JSON.parse(<<~'PACKAGE')
  {
    "title": "Онлайн-запись на услуги — исправление дублей бронирований",
    "blocks": [
      {
        "id": "R-1",
        "section": "objective",
        "status": "proposed",
        "human": "На действующем сайте записи на услуги иногда два клиента бронируют одно время, а иногда форма выдаёт ошибку. Нужно, чтобы корректная запись сохранялась и клиент получал понятный результат.",
        "technical": "Воспроизвести сбой существующего Rails/PostgreSQL приложения. Версии, схема, фактический HTTP-ответ и причина пока не проверены; не предполагать конкретную ошибку в коде.",
        "evidence_ids": []
      },
      {
        "id": "R-2",
        "section": "scope",
        "status": "proposed",
        "human": "Клиент выбирает дату и время, указывает имя и email; сотрудники управляют записями. Сохранить текущий интерфейс и проверять обязательные поля.",
        "technical": "Проверить серверную валидацию имени, email и интервала, существующую модель записи и авторизацию действий сотрудников; не менять дизайн или добавлять новый интерфейс без отдельного согласования.",
        "evidence_ids": []
      },
      {
        "id": "R-3",
        "section": "functions",
        "status": "unknown",
        "human": "Сколько клиентов могут одновременно записаться на один временной интервал?",
        "technical": "Согласовать бизнес-инвариант вместимости до выбора транзакционной стратегии и схемы БД.",
        "evidence_ids": [],
        "decision_kind": "booking_capacity_v1"
      },
      {
        "id": "R-4",
        "section": "functions",
        "status": "unknown",
        "human": "Если на один интервал допускается несколько записей, как определяется лимит мест?",
        "technical": "Уточнить постоянную или переменную вместимость, источник лимита и поведение при конкурентном запросе.",
        "evidence_ids": [],
        "decision_kind": "booking_seat_limit_v1",
        "depends_on": "R-3"
      },
      {
        "id": "R-5",
        "section": "dependencies",
        "status": "unknown",
        "human": "В каком часовом поясе должны отображаться и проверяться интервалы записи?",
        "technical": "Проверить бизнес-часовой пояс, хранение времени и граничные случаи, не менять существующие даты без проверки.",
        "evidence_ids": [],
        "decision_kind": "business_timezone_v1"
      },
      {
        "id": "R-6",
        "section": "functions",
        "status": "unknown",
        "human": "Как клиент узнаёт, что запись успешно сохранена?",
        "technical": "Проверить существующее экранное подтверждение. Email только при согласовании и проверке инфраструктуры доставки.",
        "evidence_ids": [],
        "decision_kind": "booking_confirmation_v1"
      },
      {
        "id": "R-7",
        "section": "dependencies",
        "status": "unknown",
        "human": "Можете ли вы описать обезличенные шаги, при которых возникают дубли или ошибка формы?",
        "technical": "Запросить последовательность действий, интервалы, обезличенные статусы ответа и логи. Проверить исходный код до вывода о причине.",
        "evidence_ids": [],
        "decision_kind": "reproduction_evidence_v1"
      },
      {
        "id": "R-8",
        "section": "dependencies",
        "status": "unknown",
        "human": "Есть ли тестовая среда, где можно воспроизвести проблему без влияния на реальные записи?",
        "technical": "Согласовать отдельный безопасный доступ и тестовые данные. Production-деплой только после отдельной приёмки и разрешения.",
        "evidence_ids": [],
        "decision_kind": "staging_access_v1"
      },
      {
        "id": "R-9",
        "section": "acceptance",
        "status": "unknown",
        "human": "Какие сценарии нужно проверить перед приёмкой исправления?",
        "technical": "Связать выбранные сценарии с требованиями, включая конкурентные запросы и согласованный лимит; не подменять результаты тестов обещаниями.",
        "evidence_ids": [],
        "decision_kind": "booking_acceptance_v1"
      },
      {
        "id": "R-10",
        "section": "exclusions",
        "status": "excluded",
        "human": "В этот заказ не входят онлайн-оплата, редизайн сайта и новое мобильное приложение.",
        "technical": "Ограничить изменения текущим процессом записи и относящимися к нему проверками. Расширение объёма требует отдельного решения.",
        "evidence_ids": []
      },
      {
        "id": "R-11",
        "section": "implementation",
        "status": "proposed",
        "human": "Специалист предложит способ исправления после диагностики и объяснит, какие изменения необходимы. Сроки и стоимость согласуем отдельно.",
        "technical": "Проверить модель данных, транзакции и ограничения; уникальный индекс или иной механизм только при совместимости с реальной схемой. Оценка после диагностики, отдельное согласование миграции и деплоя.",
        "evidence_ids": []
      }
    ]
  }
PACKAGE

key = Digest::MD5.hexdigest("rails-calendar-local-b1-booking-20261206-v1")
protected_models = [ClientRequestInvitation, ProjectIntake, IntakeAnswer, IntakeMessage,
                    IntakeRequirementSet, IntakeSpecVersion, AiSpendEntry, User]
draft = nil
created = false
workspace.with_lock(requires_new: true) do
  counts = protected_models.map(&:count)
  reference_before = reference.reload.attributes
  context = InvitationDraft::Context.new(owner: owner, workspace: workspace,
    allow_private_classifications: true)
  canonical = InvitationDraft::Protocol::Package.new(payload, allowed_evidence_ids: context.evidence_ids)
  draft = workspace.invitation_draft_sessions.find_by(creation_key: key)
  if draft
    raise "Existing B1 differs; no overwrite" unless draft.title == title && draft.goal == goal &&
      draft.locale == "ru" && draft.state == "ready" && draft.selection_seed.blank? &&
      draft.invitation_draft_revisions.count == 1 &&
      draft.invitation_draft_revisions.first.package == canonical.payload
  else
    raise "Existing B1 title; inspect manually before creating" if workspace.invitation_draft_sessions.exists?(title: title)
    draft = workspace.invitation_draft_sessions.create!(creation_key: key,
      title: title, goal: goal, locale: "ru", state: "ready", selection_seed: {})
    Activity::Recorder.record_saved_task!(workspace: workspace, draft: draft, action: :created)
    InvitationDraft::RevisionWriter.persist!(draft: draft, revision: draft.lock_version,
      context: context, payload: payload)
    created = true
  end
  preview = InvitationDraft::DeliveryPreview.call(owner: owner, draft: draft)
  raise "B1 preview mismatch" unless preview.fetch(:document_number) == 1 &&
    preview.fetch(:package_digest) == canonical.digest &&
    preview.fetch(:client_document) == canonical.documents(locale: "ru").fetch("client") &&
    preview.fetch(:approval_required)
  raise "Unexpected side effect" unless counts == protected_models.map(&:count) &&
    reference.reload.attributes == reference_before && draft.ai_spend_entries.none?
end
puts "B1_DRAFT_ID=#{draft.id}"
puts "B1_DRAFT_CREATED=#{created ? 'YES' : 'NO'}"
puts "B1_PROPOSAL_READY=PASS"
puts "B1_NO_INVITATION_NO_CLIENT_ANSWERS_NO_SPEND=PASS"
