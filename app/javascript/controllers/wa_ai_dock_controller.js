import { Controller } from "@hotwired/stimulus"
import { confirmationPending, requestConfirmation } from "../lib/wa_confirmation"
import { paidConfirmationCopy } from "../lib/wa_turbo_confirmation"

// White Atlas owner dock: close only on explicit user intent (launcher or Escape).
// Custom combobox menus may be rendered outside <details>; clicking their options
// must not collapse the assistant or discard in-progress form state.
export default class extends Controller {
  connect() {
    this.paidButton = this.element.querySelector(".wa-ai-dock__submit")
    if (this.paidButton?.dataset.waAiDockAvailable === "true") this.paidButton.disabled = false
    this.onKeydown = (event) => {
      if (event.key !== "Escape" || !this.element.open || confirmationPending(document)) return
      // Let an open nested combobox handle its own Escape before closing the dock.
      if (event.target.closest("[role='listbox'], [role='combobox'][aria-expanded='true']")) return
      this.element.open = false
      this.element.querySelector("summary")?.focus()
    }
    this.onBeforeCache = () => { this.element.open = false }
    document.addEventListener("keydown", this.onKeydown)
    document.addEventListener("turbo:before-cache", this.onBeforeCache)
  }

  disconnect() {
    if (this.paidButton) this.paidButton.disabled = true
    document.removeEventListener("keydown", this.onKeydown)
    document.removeEventListener("turbo:before-cache", this.onBeforeCache)
  }

  async confirmPaid(event) {
    const form = event.target
    if (this.approvedForm === form) {
      this.approvedForm = null
      return
    }
    event.preventDefault()
    const button = this.paidButton
    const consent = form.querySelector("#wa-dock-paid-consent")
    if (this.confirmingPaid || !button || button.disabled || button.form !== form ||
        event.submitter !== button || !consent || consent.value !== "0") return

    const doc = form.ownerDocument
    const source = doc.location.href
    const snapshot = () => JSON.stringify([form.action, form.method, form.dataset.waAiDockConsent,
      Array.from(new FormData(form).entries())])
    const original = snapshot()
    const current = () => this.element.isConnected && this.element.open && form.isConnected &&
      button.isConnected && !button.disabled && button.form === form &&
      consent.value === "0" && doc.location.href === source && snapshot() === original
    const [title, cancel, approve] = paidConfirmationCopy(doc)
    this.confirmingPaid = true
    try {
      const accepted = await requestConfirmation(doc, {
        kind: "paid", title, message: form.dataset.waAiDockConsent, cancel, approve, isCurrent: current
      })
      if (!accepted || !current() || !form.checkValidity()) return
      consent.value = "1"
      this.approvedForm = form
      form.requestSubmit(button)
    } finally {
      consent.value = "0"
      this.approvedForm = null
      this.confirmingPaid = false
    }
  }

  close() {
    this.element.open = false
    this.element.querySelector("summary")?.focus()
  }
}
