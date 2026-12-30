Rails.application.routes.draw do
  post "/language", to: "locales#update", as: :language
  # RC-032: local owner bootstrap and DB-backed account sessions.
  get "/sign_up", to: "registrations#new", as: :sign_up
  post "/sign_up", to: "registrations#create"
  get "/sign_in", to: "account_sessions#new", as: :sign_in
  post "/sign_in", to: "account_sessions#create", as: :account_session
  delete "/sign_out", to: "account_sessions#destroy", as: :sign_out

  # RC-034: owner-only synthetic quiz; legacy intake interview stays intact.
  get "/project_intakes/:project_intake_id/quiz", to: "intake_quizzes#show", as: :project_intake_quiz
  get "/project_intakes/:project_intake_id/quiz/review", to: "intake_quizzes#review", as: :review_project_intake_quiz
  patch "/project_intakes/:project_intake_id/quiz/:question_key", to: "intake_quizzes#update", as: :project_intake_quiz_answer

  # Verification-gated client account creation. No private owner grants.
  get "/register", to: "client_registrations#new", as: :client_registration
  post "/register", to: "client_registrations#create"
  get "/register/verify", to: "client_registrations#verify_form", as: :verify_client_registration
  post "/register/verify", to: "client_registrations#verify"
  post "/register/resend", to: "client_registrations#resend", as: :resend_client_registration
  get "/register/privacy", to: "client_registrations#privacy", as: :client_registration_privacy
  get "/client", to: "client_home#show", as: :client_home
  get "/client/cabinet", to: "client_home#show", as: :client_cabinet
  # Private local-only client photo; no public Active Storage routes.
  post "/client/avatar", to: "client_avatars#create", as: :client_avatars
  get "/client/avatar/:attachment_id", to: "client_avatars#file", as: :client_avatar_file
  # Verified-client, local-only, fictional request handoff pilot.
  get "/workspace/badges", to: "workspace_badges#show", as: :workspace_badges
  get "/contacts", to: "workspace_contacts#index", as: :workspace_contacts
  get "/contacts/:id", to: "workspace_contacts#show", as: :workspace_contact
  patch "/contacts/:id", to: "workspace_contacts#update"
  get "/client/notifications", to: "client_notifications#index", as: :client_notifications
  get "/client/calendar", to: "client_calendar#month", as: :client_calendar
  get "/client/calendar/day", to: "client_calendar#day", as: :client_calendar_day
  get "/client/invitations", to: "addressed_client_invitations#index", as: :addressed_client_invitations
  get "/client/invitations/:id", to: "addressed_client_invitations#show", as: :addressed_client_invitation
  post "/client/invitations/:id/read", to: "addressed_client_invitations#read", as: :read_addressed_client_invitation
  post "/client/invitations/:id/claim", to: "addressed_client_invitations#claim", as: :claim_addressed_client_invitation
  get "/client/requests/new", to: "client_requests#new", as: :new_client_request
  post "/client/requests", to: "client_requests#create", as: :client_requests
  get "/client/requests/:id", to: "client_requests#show", as: :client_request
  get "/client/requests/:id/edit", to: "client_requests#edit", as: :edit_client_request
  patch "/client/requests/:id", to: "client_requests#update"
  post "/client/requests/:id/submit", to: "client_requests#submit", as: :submit_client_request

  # E2: fragment-token landing, filtered POST preview and verified-client claim.
  get "/invite", to: "client_invitations#landing", as: :client_invitation
  post "/invite/preview", to: "client_invitations#preview"
  get "/invite/preview", to: "client_invitations#show", as: :client_invitation_preview
  post "/invite/claim", to: "client_invitations#claim", as: :claim_client_invitation
  post "/client/requests/:id/reply", to: "client_requests#reply", as: :reply_client_request
  post "/client/requests/:id/review", to: "client_requests#review", as: :review_client_request

  # E2.3: private source-traced requirements candidate drafts (no AI call).
  get "/workspace/intakes/:id/requirements", to: "owner_requirements#show", as: :owner_requirements
  post "/workspace/intakes/:id/requirements", to: "owner_requirements#create"
  patch "/workspace/intakes/:id/requirements", to: "owner_requirements#update"

  # Owner-only notification inbox; viewing GET never changes read state.
  get "/workspace/notifications", to: "owner_notifications#index", as: :owner_notifications
  post "/workspace/notifications/read_all", to: "owner_notifications#read_all", as: :read_all_owner_notifications
  post "/workspace/notifications/:id/read", to: "owner_notifications#read", as: :read_owner_notification

  # Canonical owner workspace activity; metadata exports contain no private drafts.
  get "/workspace/outbox/health", to: "owner_outbox_health#index", as: :owner_outbox_health
  get "/workspace/activity", to: "owner_activity_events#index", as: :owner_activity_events
  get "/workspace/activity/:id.txt", to: "owner_activity_events#export", as: :export_owner_activity_event

  # Owner artifact library. Downloads are generated from persisted source records.
  get "/workspace/library", to: "owner_artifacts#index", as: :owner_artifacts
  get "/workspace/library/:kind/:id.txt", to: "owner_artifacts#export", as: :export_owner_artifact

  # Private owner entry, never a public client cabinet.
  get "/workspace", to: "workspace#home", as: :workspace
  get "/workspace/invitation-composer", to: "owner_invitation_drafts#composer", as: :owner_invitation_composer
  get "/workspace/invitation-history", to: "owner_invitation_drafts#history", as: :owner_invitation_history
  resources :owner_invitation_drafts, path: "workspace/invitation-drafts", only: [:index, :create, :show], defaults: { format: :json } do
    post :authorize_ai, on: :member
    post :revoke_ai, on: :member
    post :discover, on: :member
    post :followup, on: :member
    post :recover, on: :member
    post :compose, on: :member
    post :recover_composition, on: :member
    post :refine, on: :member
    post :refinement_candidate, on: :member
    post :apply_refinement, on: :member
    post :discard_refinement, on: :member
    get "revisions/:number/preview", action: :preview, as: :preview, on: :member
    get "revisions/:number/notes", action: :private_notes, as: :private_notes, on: :member
    patch "revisions/:number/notes", action: :save_private_note, on: :member
    patch :update_selection, on: :member
    get :selection_checkpoint, on: :member
    patch :save_selection_checkpoint, on: :member
    delete :discard_selection_checkpoint, on: :member
    patch :answer, on: :member
    get :revisions, on: :member
    get :delivery_preview, on: :member
    post :delivery_review, on: :member
    get :task_plan_page, on: :member
    post :task_context_review, on: :member
    post :task_plan, on: :member
    get :task_plan_result, on: :member
    post :deliver, on: :member
    get "revisions/:number/:audience", action: :document, as: :document, on: :member
  end

  get "/workspace/invitations", to: "owner_invitations#index", as: :owner_invitations
  post "/workspace/invitations", to: "owner_invitations#create"
  post "/workspace/invitations/ai_draft", to: "owner_invitations#ai_draft", as: :owner_invitation_ai_draft
  get "/workspace/invitations/:id", to: "owner_invitations#show", as: :owner_invitation
  patch "/workspace/invitations/:id/ai_draft", to: "owner_invitations#attach_ai_draft", as: :attach_owner_invitation_ai_draft
  post "/workspace/invitations/:id/revoke", to: "owner_invitations#revoke", as: :revoke_owner_invitation

  # RC052: owner-only professional intelligence, AI review and immutable approval.
  get "/workspace/setup", to: "owner_setup#show", as: :owner_setup
  patch "/workspace/setup/sections/:section_key", to: "owner_setup#update", as: :owner_setup_section
  get "/workspace/setup/review", to: "owner_setup#review", as: :owner_setup_review
  post "/workspace/setup/suggest", to: "owner_setup#suggest", as: :owner_setup_suggest
  post "/workspace/setup/approve", to: "owner_setup#approve", as: :owner_setup_approve
  get "/workspace/practice", to: "owner_setup#practice", as: :owner_practice
  patch "/workspace/practice/discovery/answer", to: "owner_setup#save_discovery_answer", as: :owner_discovery_answer
  post "/workspace/practice/discovery/start_adaptive", to: "owner_setup#start_adaptive_discovery", as: :start_adaptive_owner_discovery
  post "/workspace/practice/discovery/refresh", to: "owner_setup#refresh_discovery", as: :refresh_owner_discovery
  post "/workspace/practice/discovery/recover", to: "owner_setup#recover_discovery", as: :recover_owner_discovery
  post "/workspace/practice/discovery/evidence/extract", to: "owner_setup#extract_discovery_evidence", as: :extract_owner_discovery_evidence
  post "/workspace/practice/discovery/evidence/apply", to: "owner_setup#apply_discovery_evidence", as: :apply_owner_discovery_evidence
  post "/workspace/practice/discovery/inventory/confirm", to: "owner_setup#confirm_discovery_inventory", as: :confirm_owner_discovery_inventory
  post "/workspace/practice/discovery/opportunities/generate", to: "owner_setup#generate_discovery_opportunities", as: :generate_owner_discovery_opportunities
  post "/workspace/practice/discovery/opportunities/review", to: "owner_setup#review_discovery_opportunities", as: :review_owner_discovery_opportunities
  post "/workspace/practice/discovery/portfolio_faq/case_declaration", to: "owner_setup#declare_discovery_case", as: :owner_discovery_case_declaration
  patch "/workspace/practice/discovery/portfolio_faq/case_draft", to: "owner_setup#prepare_discovery_case_draft", as: :owner_discovery_case_draft
  patch "/workspace/practice/discovery/portfolio_faq/case_source", to: "owner_setup#save_discovery_case_source_link", as: :owner_discovery_case_source_link
  patch "/workspace/practice/discovery/portfolio_faq/case_associations", to: "owner_setup#save_discovery_case_associations", as: :owner_discovery_case_associations
  patch "/workspace/practice/discovery/portfolio_faq/case_artifact", to: "owner_setup#save_discovery_case_artifact", as: :owner_discovery_case_artifact
  get "/workspace/practice/discovery/portfolio_faq/case_artifact/:case_id/:attachment_id", to: "owner_setup#discovery_case_artifact_file", as: :owner_discovery_case_artifact_file
  get "/workspace/practice/discovery/portfolio_faq/case_artifact/:case_id/:attachment_id/preview", to: "owner_setup#preview_discovery_case_artifact", as: :owner_discovery_case_artifact_preview
  post "/workspace/practice/discovery/portfolio_faq/generate", to: "owner_setup#generate_discovery_portfolio_faq", as: :generate_owner_discovery_portfolio_faq
  post "/workspace/practice/discovery/portfolio_faq/review", to: "owner_setup#review_discovery_portfolio_faq", as: :review_owner_discovery_portfolio_faq
  post "/workspace/practice/discovery/commercial_candidates/revoke", to: "owner_setup#revoke_discovery_commercial_candidate", as: :revoke_owner_discovery_commercial_candidate
  post "/workspace/practice/discovery/commercial_candidates/replace", to: "owner_setup#replace_discovery_commercial_candidate", as: :replace_owner_discovery_commercial_candidate
  post "/workspace/practice/discovery/generate", to: "owner_setup#generate_discovery", as: :generate_owner_discovery

  # RC055.1f: owner-only, consented and reviewable AI draft generator.
  get "/workspace/assistant", to: "owner_ai_assistant#show", as: :owner_ai_assistant
  post "/workspace/assistant/drafts", to: "owner_ai_assistant#create", as: :create_owner_ai_draft
  post "/workspace/assistant/navigate", to: "owner_ai_assistant#navigate", as: :navigate_owner_ai
  post "/workspace/assistant/drafts/:entry_id/apply", to: "owner_ai_assistant#apply", as: :apply_owner_ai_draft

  # RC055.1f C2.1b: durable private owner notes only; no paid AI request.
  get "/workspace/assistant/conversations", to: "owner_ai_conversations#index", as: :owner_ai_conversations
  post "/workspace/assistant/conversations", to: "owner_ai_conversations#create"
  get "/workspace/assistant/conversations/:id", to: "owner_ai_conversations#show", as: :owner_ai_conversation
  post "/workspace/assistant/conversations/:id/messages", to: "owner_ai_conversations#add_message", as: :owner_ai_conversation_messages
  get "/workspace/assistant/conversations/:id/messages/:message_id/files/:attachment_id", to: "owner_ai_conversations#file", as: :owner_ai_conversation_file
  patch "/workspace/assistant/conversations/:id/title", to: "owner_ai_conversations#rename", as: :rename_owner_ai_conversation
  post "/workspace/assistant/conversations/:id/archive", to: "owner_ai_conversations#archive", as: :archive_owner_ai_conversation
  post "/workspace/assistant/conversations/:id/restore", to: "owner_ai_conversations#restore", as: :restore_owner_ai_conversation
  delete "/workspace/assistant/conversations/:id/remove", to: "owner_ai_conversations#remove", as: :remove_owner_ai_conversation

  # RC055.1: private owner-controlled service offering revisions.
  get "/workspace/services", to: "owner_service_offerings#index", as: :owner_services
  get "/workspace/services/ai", to: "owner_catalogue_ai#index", as: :owner_catalogue_ai
  post "/workspace/services/ai/run", to: "owner_catalogue_ai#run", as: :run_owner_catalogue_ai
  post "/workspace/services/ai/apply_all", to: "owner_catalogue_ai#apply_all", as: :apply_all_owner_catalogue_ai
  post "/workspace/services/ai/apply/:offering_id", to: "owner_catalogue_ai#apply", as: :apply_owner_catalogue_ai
  post "/workspace/services/sync", to: "owner_service_offerings#sync", as: :sync_owner_services
  post "/workspace/services/approve_all", to: "owner_service_offerings#approve_all", as: :approve_all_owner_services
  get "/workspace/services/new", to: "owner_service_offerings#new", as: :new_owner_service
  post "/workspace/services", to: "owner_service_offerings#create"
  # RC055.1c: local-only owner-scoped media. Direct Active Storage routes disabled.
  post "/workspace/services/:id/media", to: "owner_service_media_items#create", as: :owner_service_media_items
  post "/workspace/services/:id/media/:media_id/approve", to: "owner_service_media_items#approve", as: :approve_owner_service_media
  delete "/workspace/services/:id/media/:media_id", to: "owner_service_media_items#archive", as: :archive_owner_service_media
  get "/workspace/services/:id/media/:media_id/file", to: "owner_service_media_items#file", as: :owner_service_media_file
  get "/workspace/services/:id", to: "owner_service_offerings#show", as: :owner_service
  patch "/workspace/services/:id/draft", to: "owner_service_offerings#update_draft", as: :owner_service_draft
  post "/workspace/services/:id/approve", to: "owner_service_offerings#approve", as: :approve_owner_service
  post "/workspace/services/:id/publish", to: "owner_service_offerings#publish", as: :publish_owner_service
  post "/workspace/services/:id/unpublish", to: "owner_service_offerings#unpublish", as: :unpublish_owner_service
  post "/workspace/services/:id/new_revision", to: "owner_service_offerings#new_revision", as: :revise_owner_service
  get "/workspace/practice/capabilities", to: "owner_capabilities#index", as: :owner_capabilities
  patch "/workspace/practice/capabilities/:capability_key", to: "owner_capabilities#update", as: :owner_capability
  delete "/workspace/practice/capabilities/:capability_key", to: "owner_capabilities#discard", as: :discard_owner_capability
  post "/workspace/practice/capabilities/suggest", to: "owner_capabilities#suggest", as: :suggest_owner_capabilities
  post "/workspace/practice/capabilities/approve", to: "owner_capabilities#approve", as: :approve_owner_capabilities
  get "/workspace/cabinet", to: "owner_setup#cabinet", as: :owner_cabinet
  post "/workspace/avatar", to: "owner_avatars#create", as: :owner_avatars
  get "/workspace/avatar/:attachment_id", to: "owner_avatars#file", as: :owner_avatar_file
  get "/workspace/ai", to: "owner_setup#ai_activity", as: :owner_ai_activity

  # Public commercial showcase; never accepts or stores visitor contact data.
  get "/services", to: "marketing#index", as: :services
  root "pages#home"
  get "calendar/day", to: "pages#day", as: :calendar_day
  get "calendar/hour", to: "pages#hour", as: :calendar_hour

  namespace :admin do
    get "login", to: "sessions#new", as: :login
    post "login", to: "sessions#create", as: :session
    delete "logout", to: "sessions#destroy", as: :logout
  end

  resources :consultations

  # Public intake is disabled unless an explicitly synthetic demo is enabled.
  resources :project_intakes, only: %i[new create show] do
    member do
      post :reply
      post :acknowledge
    end
  end

  namespace :admin do
    resources :project_intakes, only: [:index] do
      member do
        post :draft_spec
        get :edit_spec
        patch :revise_spec
        post :approve_spec
        post :plan
      end
    end
  end
end
