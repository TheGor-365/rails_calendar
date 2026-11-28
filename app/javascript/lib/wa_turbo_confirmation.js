import { requestConfirmation } from "./wa_confirmation"

// Turbo 8.0.23 awaits config.forms.confirm(message, form, submitter).
// Unmigrated sites retain the native confirmation until individually reviewed.
export function installTurboConfirmation(turbo) {
  if (!turbo?.config?.forms) throw new Error("Turbo confirmation API unavailable")
  const previous = turbo.config.forms.confirm
  turbo.config.forms.confirm = async (message, form, submitter) => {
    const kind = submitter?.dataset.waConfirmKind || form?.dataset.waConfirmKind
    if (!kind) return typeof previous === "function"
      ? previous(message, form, submitter) : window.confirm(message)
    if (kind !== "destructive" || !form?.isConnected) return false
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
      snapshot() === original
    const copy = {
      en: ["Confirm removal", "Cancel", "Remove"],
      ru: ["Подтвердите удаление", "Отмена", "Удалить"],
      hy: ["Հաստատեք հեռացումը", "Չեղարկել", "Հեռացնել"],
      es: ["Confirmar eliminación", "Cancelar", "Eliminar"]
    }[doc.documentElement.lang] || ["Confirm removal", "Cancel", "Remove"]
    try {
      const approved = await requestConfirmation(doc, {
        kind, title: copy[0], message, cancel: copy[1], approve: copy[2], isCurrent: current
      })
      return approved && current()
    } catch (_) { return false }
  }
}
