import { Controller } from "@hotwired/stimulus"
import { requestConfirmation } from "../lib/wa_confirmation"

// Direct-page contextual decisions. Embedded workflows use wa-page-dialog's
// existing parent-owned dirty/pending guard; never show two confirmations.
export default class extends Controller {
  connect() {
    this.form = this.element.querySelector("#contextual-decision-form, #adaptive-evidence-apply-form, #adaptive-opportunity-review-form, #adaptive-portfolio-faq-review-form")
    if (!this.form || (window.parent !== window && window.frameElement?.hasAttribute("data-wa-embedded-page"))) return
    // Stimulus can connect/reconnect after native controls have already changed.
    // Reset only a detached copy to the server-rendered defaults; never clear the live draft.
    const baseline = this.form.cloneNode(true)
    baseline.reset()
    this.initial = this.snapshot(baseline)
    this.invalid = this.form.dataset.waInvalidDraft === "true"
    this.pending = false
    this.redirect = null
    this.allowed = null
    this.departing = false
    this.onStart = () => { this.pending = true; this.redirect = null }
    this.onResponse = event => {
      const response = event.detail?.fetchResponse
      if (this.pending && response?.succeeded && response.redirected && response.isHTML) {
        const url = response.location
        const destination = this.form.dataset.waRedirectPath || new URL(this.form.action).pathname + "/edit"
        if (url.origin === location.origin && url.pathname === destination) this.redirect = url
      }
    }
    this.onEnd = event => {
      this.pending = false
      if (!event.detail?.success) { this.redirect = null; this.departing = false }
    }
    this.onVisit = event => this.beforeVisit(event)
    this.onUnload = event => {
      if (this.departing || this.pending || !this.dirty()) return
      event.preventDefault()
      event.returnValue = ""
    }
    this.form.addEventListener("turbo:submit-start", this.onStart)
    this.form.addEventListener("turbo:before-fetch-response", this.onResponse)
    this.form.addEventListener("turbo:submit-end", this.onEnd)
    document.addEventListener("turbo:before-visit", this.onVisit)
    window.addEventListener("beforeunload", this.onUnload)
  }

  snapshot(form = this.form) {
    const values = Array.from(new FormData(form)).filter(([key]) =>
      ["option_id", "option_ids[]", "note"].includes(key) ||
      /^assessments\[(O-[1-5])\]$/.test(key) ||
      /^decisions\[[FP]-[0-9a-f]{64}\]$/.test(key))
    const selected = new Set(values.filter(([key]) => ["option_id", "option_ids[]"].includes(key)).map(([, value]) => value))
    // Disabled is a dynamic presentation property; compare selected controls
    // against cloned server defaults, not the live disabled state copied by cloneNode.
    // Keep legacy selects and compact icon-radio groups in the same snapshot contract.
    form.querySelectorAll("select[data-wa-choice-assessment], [data-wa-choice-assessment] input[type=radio]:checked").forEach(control => {
      const id = control.name.match(/^assessments\[(O-[1-5])\]$/)?.[1]
      if (selected.has(id) && !values.some(([key]) => key === control.name)) values.push([control.name, control.value])
    })
    form.querySelectorAll("textarea[data-wa-choice-condition]").forEach(control => {
      const id = control.name.match(/^conditions\[(O-[1-5])\]$/)?.[1]
      if (selected.has(id)) values.push([control.name, control.value])
    })
    return JSON.stringify(values)
  }

  dirty() { return this.invalid || this.snapshot() !== this.initial }

  async beforeVisit(event) {
    if (!event.detail?.url) return
    const url = new URL(event.detail.url, location.href)
    if (url.origin !== location.origin) return
    if (this.redirect && url.pathname === this.redirect.pathname && url.search === this.redirect.search) {
      this.departing = true
      this.redirect = null
      return
    }
    if (this.allowed === url.href) {
      this.allowed = null
      this.departing = true
      return
    }
    if (this.pending || this.redirect) { event.preventDefault(); return }
    if (!this.dirty()) return
    // Hash-only scroll within the same committed question is not departure.
    if (url.pathname === location.pathname && url.search === location.search && url.hash !== location.hash) return
    event.preventDefault()
    const dialog = document.querySelector("dialog.wa-confirm-dialog")
    const snapshot = this.snapshot()
    const source = location.href
    const current = () => this.form.isConnected && location.href === source && !this.pending && this.snapshot() === snapshot
    const approved = await requestConfirmation(document, {
      kind: "discard",
      title: dialog?.querySelector("#wa-discard-title")?.textContent,
      message: dialog?.querySelector("#wa-discard-description")?.textContent,
      cancel: dialog?.querySelector("[data-wa-page-dialog-target='keepEditing']")?.textContent,
      approve: dialog?.querySelector("[data-action='wa-page-dialog#confirmDiscard']")?.textContent,
      isCurrent: current
    })
    if (!approved || !current()) return
    this.allowed = url.href
    window.Turbo.visit(url.href)
  }

  disconnect() {
    if (!this.onVisit) return
    this.form.removeEventListener("turbo:submit-start", this.onStart)
    this.form.removeEventListener("turbo:before-fetch-response", this.onResponse)
    this.form.removeEventListener("turbo:submit-end", this.onEnd)
    document.removeEventListener("turbo:before-visit", this.onVisit)
    window.removeEventListener("beforeunload", this.onUnload)
  }
}
