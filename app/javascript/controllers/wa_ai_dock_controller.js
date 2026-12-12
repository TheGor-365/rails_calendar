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
    this.onToggle = () => {
      if (!this.element.open) return
      const brief = this.element.querySelector("#wa-dock-brief")
      if (brief) this.application.getControllerForElementAndIdentifier(brief, "wa-autogrow")?.resize()
    }
    this.element.addEventListener("toggle", this.onToggle)
    this.onBeforeCache = () => { this.element.open = false }
    document.addEventListener("keydown", this.onKeydown)
    document.addEventListener("turbo:before-cache", this.onBeforeCache)
  }

  disconnect() {
    if (this.paidButton) this.paidButton.disabled = true
    this.element.removeEventListener("toggle", this.onToggle)
    document.removeEventListener("keydown", this.onKeydown)
    document.removeEventListener("turbo:before-cache", this.onBeforeCache)
  }

  // A workflow response must match an existing server-rendered anchor.
  // The canonical page dialog owns navigation and return, not this dock.
  async navigate(event) {
    event.preventDefault()
    if (this.navigationPending) return
    const form = event.target
    const field = form.elements.namedItem("command")
    const button = event.submitter || form.querySelector("button[type=submit]")
    const status = this.element.querySelector("[data-wa-navigation-status]")
    const source = location.href
    const command = field.value
    const current = () => form.isConnected && this.element.open &&
      location.href === source && field.value === command &&
      !document.querySelector("dialog[open]")
    const body = new FormData(form)
    this.navigationPending = true
    if (button) button.disabled = true
    if (status) status.textContent = ""
    try {
      const response = await fetch(form.action, {
        method: "POST", body, credentials: "same-origin", redirect: "error",
        headers: { Accept: "application/json", "X-CSRF-Token": document.querySelector("meta[name=csrf-token]")?.content || "" }
      })
      if (!response.ok) throw new Error("navigation")
      const result = await response.json()
      if (!current()) return
      const url = new URL(result.path, location.href)
      if (url.origin !== location.origin || !["http:", "https:"].includes(url.protocol)) throw new Error("destination")
      if (result.presentation === "workflow") {
        const link = Array.from(this.element.querySelectorAll("a[data-wa-navigation-action][data-wa-page-dialog]"))
          .find(candidate => candidate.dataset.waNavigationAction === result.action && candidate.href === url.href)
        if (!link) throw new Error("unregistered workflow")
        link.click()
      } else if (result.presentation === "legacy") {
        window.location.assign(url.href)
      } else {
        throw new Error("presentation")
      }
    } catch (_) {
      if (current() && status) status.textContent = form.dataset.waNavigationError
    } finally {
      this.navigationPending = false
      if (button?.isConnected) button.disabled = false
    }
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
