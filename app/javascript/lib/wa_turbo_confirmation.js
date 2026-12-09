import { requestConfirmation } from "./wa_confirmation"

export function paidConfirmationCopy(doc) {
  return {
    en: ["Confirm paid AI request", "Cancel", "Authorize paid request"],
    ru: ["Подтвердите платный запрос ИИ", "Отмена", "Разрешить платный запрос"],
    hy: ["Հաստատեք վճարովի ԱԲ հարցումը", "Չեղարկել", "Թույլատրել վճարովի հարցումը"],
    es: ["Confirmar solicitud de IA de pago", "Cancelar", "Autorizar solicitud de pago"]
  }[doc.documentElement.lang] || ["Confirm paid AI request", "Cancel", "Authorize paid request"]
}

// Turbo 8.0.23 awaits config.forms.confirm(message, form, submitter).
// Unmigrated sites retain the native confirmation until individually reviewed.
export function installTurboConfirmation(turbo) {
  if (!turbo?.config?.forms) throw new Error("Turbo confirmation API unavailable")
  const previous = turbo.config.forms.confirm
  turbo.config.forms.confirm = async (message, form, submitter) => {
    const kind = submitter?.dataset.waConfirmKind || form?.dataset.waConfirmKind
    if (!kind) return typeof previous === "function"
      ? previous(message, form, submitter) : window.confirm(message)
    if (!["destructive", "bulk", "archive", "paid", "overwrite"].includes(kind) || !form?.isConnected) return false
    // Overwrite is an explicit revision-bound apply, not a paid request or a deletion.
    const explicitName = kind === "paid" ? "paid_consent" : kind === "overwrite" ? "confirmation" : null
    const explicitSubmitter = () => !explicitName || (submitter?.name === explicitName &&
      submitter.value === "1" && submitter.form === form && !submitter.disabled)
    if (!explicitSubmitter()) return false
    const doc = form.ownerDocument
    const source = doc.location.href
    const snapshot = () => JSON.stringify([
      form.action, form.method, form.getAttribute("data-turbo-confirm"),
      form.dataset.waConfirmKind,
      submitter?.getAttribute("data-turbo-confirm"), submitter?.dataset.waConfirmKind,
      submitter?.name, submitter?.value, submitter?.getAttribute("formaction"),
      submitter?.getAttribute("formmethod"),
      Array.from(new FormData(form), ([key, value]) => [key, typeof value === "string" ? value : null])
    ])
    const original = snapshot()
    const current = () => form.isConnected && doc.location.href === source &&
      (!submitter || (submitter.isConnected && submitter.form === form)) &&
      explicitSubmitter() && snapshot() === original
    const removal = {
      en: ["Confirm removal", "Cancel", "Remove"],
      ru: ["Подтвердите удаление", "Отмена", "Удалить"],
      hy: ["Հաստատեք հեռացումը", "Չեղարկել", "Հեռացնել"],
      es: ["Confirmar eliminación", "Cancelar", "Eliminar"]
    }[doc.documentElement.lang] || ["Confirm removal", "Cancel", "Remove"]
    const bulk = {
      en: ["Confirm batch action", "Cancel", "Apply"],
      ru: ["Подтвердите массовую операцию", "Отмена", "Применить"],
      hy: ["Հաստատեք խմբային գործողությունը", "Չեղարկել", "Կիրառել"],
      es: ["Confirmar acción en lote", "Cancelar", "Aplicar"]
    }[doc.documentElement.lang] || ["Confirm batch action", "Cancel", "Apply"]
    const archive = {
      en: ["Confirm archive", "Cancel", "Archive"],
      ru: ["Подтвердите архивирование", "Отмена", "Архивировать"],
      hy: ["Հաստատեք արխիվացումը", "Չեղարկել", "Արխիվացնել"],
      es: ["Confirmar archivo", "Cancelar", "Archivar"]
    }[doc.documentElement.lang] || ["Confirm archive", "Cancel", "Archive"]
    const overwrite = {
      en: ["Confirm changes", "Cancel", "Apply"],
      ru: ["Подтвердите изменения", "Отмена", "Применить"],
      hy: ["Հաստատեք փոփոխությունները", "Չեղարկել", "Կիրառել"],
      es: ["Confirmar cambios", "Cancelar", "Aplicar"]
    }[doc.documentElement.lang] || ["Confirm changes", "Cancel", "Apply"]
    const paid = paidConfirmationCopy(doc)
    const copy = kind === "paid" ? paid : kind === "overwrite" ? overwrite : kind === "bulk" ? bulk : kind === "archive" ? archive : removal
    try {
      const approved = await requestConfirmation(doc, {
        kind, title: copy[0], message, cancel: copy[1], approve: copy[2], isCurrent: current
      })
      return approved && current()
    } catch (_) { return false }
  }
}
