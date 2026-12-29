Rails.application.config.filter_parameters += [
  :passw, :secret, :token, :_key, :crypt, :salt, :certificate,
  :otp, :code, :replay_request_token, :outbox_replay_token, :email, :ssn, :reschedule_reason, :goal, :body, :document, :answer, :history, :creation_key, :title, :instruction, :selection, :brief, :private_note, :case_source_url, :case_declaration, :artifact_file, :artifact_ai_excerpt
]
