module InvitationDraft
  # Read-only owner-side suggestions, never an authorization or a send.
  # Unknown or ambiguous facts remain empty. Never extract a recipient from
  # provider-generated documents, examples, signatures or contact lists.
  class DeliveryDefaults
    def self.call(draft:, row:)
      seed = draft.selection_seed
      items = case seed["version"]
      when "selection_v2" then seed.fetch("items", [])
      when "selection_v1" then [seed]
      else []
      end
      candidates = items.flat_map do |item|
        source = item.fetch("source", {})
        operations = item.fetch("operations", [])
        domain = source["domain"]
        values = []
        values << "rails_bugfix" if domain == "rails" && operations.include?("repair")
        values << "api_integration" if operations.include?("integration")
        values << "website" if operations.include?("new_site")
        values << "redesign" if item["situation"] == "existing" &&
          %w[frontend site].include?(source["group"]) && (operations & %w[interface responsive]).any?
        values
      end.uniq
      # Legacy drafts lack structured selections. Use conservative signals
      # in the immutable document; multiple matches require a manual choice.
      if items.empty?
        # The exact package has already been validated by the preview caller.
        # An excluded work item is not evidence of the requested category.
        package = row.package
        active = package.fetch("blocks").reject do |block|
          block.fetch("status") == "excluded" || block.fetch("section") == "exclusions"
        end
        body = ([package.fetch("title")] + active.flat_map { |block| block.values_at("human", "technical") }).join("\n")
        # Only remove an explicit negative redesign phrase. Ambiguous positive
        # candidates must still leave the field empty.
        body = body.gsub(/\b(?:no|without)\s+redesign\b|без\s+редизайн[а-яё]*/i, "")
        candidates << "rails_bugfix" if body.match?(/\brails\b/i) &&
          body.match?(/\b(?:fix|bugfix|repair|bug)\b|исправ|ошибк/i)
        candidates << "api_integration" if body.match?(/\bapi\b/i) &&
          body.match?(/integrat|интеграц/i)
        candidates << "website" if body.match?(/new (?:web ?site|landing page)|нов(?:ый|ого) сайт/i)
        candidates << "redesign" if body.match?(/redesign|редизайн/i)
      end
      # The only recipient hint supported by the existing draft model is
      # an explicit owner-authored labeled email in notes (legacy goal).
      notes = items.empty? ? draft.goal : seed.fetch("notes", "")
      emails = notes.to_s.each_line.filter_map do |line|
        match = line.match(/\A\s*(?:recipient email|email получателя)\s*:\s*(\S+)\s*\z/i)
        match && match[1].downcase
      end.uniq
      email = emails.one? && emails.first.bytesize <= 254 &&
        emails.first.match?(URI::MailTo::EMAIL_REGEXP) ? emails.first : nil
      recipient = User.find_by(email: email, role: "client") if email
      email = nil unless recipient&.verified_client? &&
        !draft.workspace.workspace_contacts.find_by(client_user_id: recipient.id)&.invitations_paused?
      { recipient_email: email,
        project_type: candidates.one? && ProjectIntake::TYPES.include?(candidates.first) ? candidates.first : nil }
    end
  end
end
