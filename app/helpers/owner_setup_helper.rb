module OwnerSetupHelper
  # The deliberate POST submitter remains the authorization signal. Only
  # the opted-in local development runtime skips the redundant UI dialog.
  def discovery_paid_confirmation_data(message_key)
    return {} if DevelopmentAiPolicy.uncapped?

    { wa_confirm_kind: "paid", turbo_confirm: t(message_key) }
  end

  def owner_profile_fill_link(css_class: "rc-action rc-action--quiet", full_label: false)
    action = OwnerAi::OperationRegistry.navigation_action("profile_fill", actor: current_user)
    return unless action

    label = t(full_label ? action.fetch(:label) : "wa_profile_discovery.fill")
    link_to rc_icon_label(action.fetch(:icon), label), action.fetch(:path),
            class: css_class, data: { wa_page_dialog: "frame", wa_navigation_action: action.fetch(:action) }
  end

  def owner_capability_title(domain, mode = "direct")
    label = OwnerIntelligence::Catalog::QUESTIONS.values
      .filter_map { |section| section.fetch(:options)[domain] }.first
    primary = mode == "ai_assisted" ? "C" : "B"
    alternate = primary == "B" ? "C" : "B"
    t("owner_setup.options.#{primary}.#{domain}",
      default: t("owner_setup.options.#{alternate}.#{domain}",
                 default: label || domain.tr("_", " ").capitalize))
  end

  def owner_capability_condition(domain)
    # A technology marked both practiced and AI-assisted is not a verified
    # autonomous delivery promise. Show the conditions before acceptance.
    t("owner_setup.requires_review")
  end
end
