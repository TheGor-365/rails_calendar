# frozen_string_literal: true

module InvitationDraft
  # Immutable v1 vocabulary for explicitly approved unresolved decision blocks.
  # Never infer a decision kind from arbitrary prose or an owner's private goal.
  # Keep existing labels/IDs stable: they are part of the signed document bytes.
  module DecisionCatalog
    LOCALES = %w[en ru es hy].freeze
    KINDS = {
      "booking_capacity_v1" => { sections: %w[functions], options: %w[single_booking multiple_seats],
        impacts: %w[capacity concurrency acceptance estimate] },
      "business_timezone_v1" => { sections: %w[dependencies], options: %w[existing_timezone specific_timezone],
        impacts: %w[time_rules acceptance estimate] },
      "booking_confirmation_v1" => { sections: %w[functions], options: %w[confirmation_ui confirmation_ui_email],
        impacts: %w[notification acceptance estimate] },
      "staging_access_v1" => { sections: %w[dependencies], options: %w[staging_available staging_unavailable],
        impacts: %w[access verification rollout estimate] },
      "reproduction_evidence_v1" => { sections: %w[dependencies risks], options: %w[reproduction_available reproduction_unavailable],
        impacts: %w[diagnosis verification estimate] },
      "booking_acceptance_v1" => { sections: %w[acceptance], options: %w[valid_booking invalid_booking occupied_slot concurrent_booking],
        impacts: %w[acceptance verification estimate], mode: "multiple" },
      "booking_seat_limit_v1" => { sections: %w[functions], options: %w[fixed_capacity variable_capacity],
        impacts: %w[capacity concurrency acceptance estimate] }
    }.transform_values { |entry| entry.transform_values(&:freeze).freeze }.freeze

    LABELS = {
      "single_booking" => ["One booking per slot","Одна запись на временной интервал","Una reserva por franja horaria","Մեկ ամրագրում յուրաքանչյուր ժամային միջակայքում"],
      "multiple_seats" => ["Several bookings per slot; capacity still to be specified","Несколько записей на интервал; вместимость нужно уточнить","Varias reservas por franja; falta definir la capacidad","Մի քանի ամրագրում նույն միջակայքում, տարողությունը պետք է հստակեցնել"],
      "existing_timezone" => ["Keep the existing business time zone; verify which one","Сохранить действующий часовой пояс; уточнить какой","Mantener la zona horaria actual del negocio; comprobar cuál","Պահպանել գործող ժամային գոտին, ճշտել թե որը"],
      "specific_timezone" => ["Specify a business time zone in the note","Указать часовой пояс бизнеса в комментарии","Indicar la zona horaria del negocio en la nota","Նշման մեջ նշել բիզնեսի ժամային գոտին"],
      "confirmation_ui" => ["Confirmation on screen","Подтверждение на экране","Confirmación en pantalla","Հաստատում էկրանին"],
      "confirmation_ui_email" => ["Confirmation on screen and by email; verify delivery infrastructure","Подтверждение на экране и по email; проверить инфраструктуру отправки","Confirmación en pantalla y por correo; verificar la infraestructura","Հաստատում էկրանին և էլփոստով, ստուգել ուղարկման ենթակառուցվածքը"],
      "staging_available" => ["Test environment available through an authorized handoff","Тестовая среда доступна через согласованную передачу доступа","Entorno de pruebas disponible mediante acceso autorizado","Թեստային միջավայրը հասանելի է թույլատրված մուտքի փոխանցմամբ"],
      "staging_unavailable" => ["No test environment available yet","Тестовая среда пока недоступна","Todavía no hay entorno de pruebas disponible","Թեստային միջավայրը դեռ հասանելի չէ"],
      "reproduction_available" => ["Can provide redacted reproduction steps or evidence","Могу предоставить обезличенные шаги воспроизведения или доказательства","Puedo proporcionar pasos o evidencias sin datos sensibles","Կարող եմ տրամադրել ապանձնավորված վերարտադրման քայլեր կամ ապացույցներ"],
      "reproduction_unavailable" => ["Cannot reliably reproduce the issue yet","Пока не удаётся надёжно воспроизвести проблему","Todavía no puedo reproducir el problema de forma fiable","Դեռ չեմ կարող վստահորեն վերարտադրել խնդիրը"],
      "valid_booking" => ["Valid booking succeeds","Корректное бронирование проходит","La reserva válida se completa","Վավեր ամրագրումը հաջողվում է"],
      "invalid_booking" => ["Invalid input shows a clear error","При некорректном вводе отображается понятная ошибка","Los datos inválidos muestran un error claro","Սխալ տվյալների դեպքում ցուցադրվում է հասկանալի սխալ"],
      "occupied_slot" => ["Unavailable slot is rejected","Недоступный интервал отклоняется","Se rechaza una franja no disponible","Անհասանելի ժամային միջակայքը մերժվում է"],
      "concurrent_booking" => ["Simultaneous requests respect the agreed capacity","Одновременные запросы соблюдают согласованную вместимость","Las solicitudes simultáneas respetan la capacidad acordada","Միաժամանակյա հարցումները պահպանում են համաձայնեցված տարողությունը"],
      "fixed_capacity" => ["Same fixed capacity for every slot (specify the number if known)","Одинаковый фиксированный лимит для всех интервалов (укажите число, если известно)","Capacidad fija igual para cada franja (indica el número si lo sabes)","Նույն հաստատուն տարողությունը բոլոր միջակայքերի համար (նշեք թիվը, եթե հայտնի է)"],
      "variable_capacity" => ["Capacity varies by slot or service","Лимит зависит от интервала или услуги","La capacidad varía según la franja o el servicio","Տարողությունը կախված է միջակայքից կամ ծառայությունից"],
      "unknown" => ["Not sure yet","Пока не знаю","Aún no lo sé","Դեռ չգիտեմ"],
      "delegate" => ["Let the specialist propose a solution","Поручить специалисту предложить решение","Que el especialista proponga una solución","Թող մասնագետը լուծում առաջարկի"]
    }.transform_values { |labels| labels.map(&:freeze).freeze }.freeze
    HEADINGS = ["Decision options", "Варианты решения", "Opciones de decisión", "Որոշման տարբերակներ"].freeze

    MULTIPLE_HINTS = ["Select all applicable scenarios, or only Not sure / Delegate.","Выберите все применимые сценарии либо только «Не знаю» / «Делегировать».","Selecciona todos los escenarios aplicables o solo No lo sé / Delegar.","Ընտրեք բոլոր կիրառելի սցենարները կամ միայն «Չգիտեմ» / «Պատվիրակել»։"].freeze

    CONDITIONAL_HINTS = ["Shown only if several bookings per slot are selected in","Показывается только при выборе нескольких записей на интервал в","Solo se muestra si se eligen varias reservas por franja en","Ցուցադրվում է միայն մի քանի ամրագրում ընտրելու դեպքում՝"].freeze

    def self.conditional_hint(parent_id, locale:)
      "#{CONDITIONAL_HINTS.fetch(LOCALES.index(locale.to_s))} #{parent_id}."
    end

    def self.mode(kind)
      KINDS.fetch(kind).fetch(:mode, "single")
    end

    def self.multiple_hint(locale:)
      MULTIPLE_HINTS.fetch(LOCALES.index(locale.to_s))
    end

    def self.valid?(kind, section:, status:)
      entry = KINDS[kind]
      entry && status == "unknown" && entry.fetch(:sections).include?(section)
    end

    def self.options(kind)
      KINDS.fetch(kind).fetch(:options) + %w[unknown delegate]
    end

    def self.label(option, locale:)
      LABELS.fetch(option).fetch(LOCALES.index(locale.to_s))
    end

    def self.heading(locale:)
      HEADINGS.fetch(LOCALES.index(locale.to_s))
    end

    def self.impacts(kind)
      KINDS.fetch(kind).fetch(:impacts)
    end

    # Selected values may still need evidence or a precise parameter. These are
    # never contractual approvals and must not be silently treated as resolved.
    def self.candidate_status(option)
      %w[single_booking confirmation_ui staging_unavailable].include?(option) ? "suggested" : "unknown"
    end
  end
end
