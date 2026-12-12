# RC055.1f: explicit, owner-only AI purposes. No model-invented Rails actions.
module OwnerAi
  class OperationRegistry
    OPERATIONS = {
      "service_copy" => {
        instruction: "Draft a concise service description with bounded included and excluded scope. Keep unverified experience conditional.",
        icon: "bi-collection", max_output_tokens: 2200
      },
      "intake_questions" => {
        instruction: "Draft a short adaptive multiple-choice client intake, with useful follow-up questions and a 'not sure' option. No private information requests.",
        icon: "bi-ui-checks-grid", max_output_tokens: 2200
      },
      "client_reply" => {
        instruction: "Draft a polite reply for the OWNER TO REVIEW; request missing facts, do not promise price, deadline or deliverables.",
        icon: "bi-chat-left-text", max_output_tokens: 1800
      },
      "plan_outline" => {
        instruction: "Draft an initial project roadmap with milestones, dependencies, assumptions, acceptance criteria and risks. It is not an agreed schedule.",
        icon: "bi-list-check", max_output_tokens: 2200
      }
    }.freeze

    NAVIGATION = {
      "workspace" => "workspace",
      "cabinet" => "owner_cabinet",
      "services" => "owner_services",
      "catalogue_ai" => "owner_catalogue_ai",
      "capabilities" => "owner_capabilities",
      "interview" => "owner_setup",
      "spending" => "owner_ai_activity"
    }.freeze

    # Free, owner-scoped workflow navigation; never a paid generation purpose.
    WORKFLOWS = {
      "profile_fill" => {
        role: "owner", resource: "professional_profile", presentation: "workflow",
        parents: %w[workspace cabinet assistant], route: :owner_practice_path,
        params: { workflow: "profile_discovery" }.freeze,
        label: "wa_profile_discovery.fill_profile", icon: "stars",
        aliases: ["заполнить профиль", "заполнить профиль с ии", "заполнить профиль ии",
                  "заполнить ии", "fill profile", "complete profile", "rellenar perfil",
                  "լրացնել պրոֆիլը"].freeze
      }.freeze
    }.freeze

    def self.navigation_action(key, actor:)
      definition = WORKFLOWS[key.to_s]
      return unless definition && actor&.role == definition.fetch(:role)

      definition.merge(action: key.to_s, path: workflow_path(definition))
    end

    def self.workflow_path(definition)
      Rails.application.routes.url_helpers.public_send(definition.fetch(:route), **definition.fetch(:params))
    end

    def self.fetch(key)
      OPERATIONS[key.to_s]
    end

    def self.keys
      OPERATIONS.keys
    end
  end
end
