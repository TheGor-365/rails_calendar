import { Controller } from "@hotwired/stimulus"
import { confirmationPending, requestConfirmation } from "../lib/wa_confirmation"

// Local, no-network feedback for the synthetic quiz. The persisted answer is
// always controlled by IntakeQuizzesController and revisioned server-side.
export default class extends Controller {
  static targets = ["state", "count", "unsure", "other"]
  static values = { one: String, many: String, none: String, dirty: String, clean: String, leave: String }

  connect() {
    this.submitting = false
    this.visitGeneration = 0
    this.resumeVisit = null
    this.original = this.snapshot()
    this.onVisit = this.beforeVisit.bind(this)
    this.onUnload = this.beforeUnload.bind(this)
    document.addEventListener("turbo:before-visit", this.onVisit)
    window.addEventListener("beforeunload", this.onUnload)
    this.refresh()
  }

  disconnect() {
    this.visitGeneration += 1
    this.resumeVisit = null
    document.removeEventListener("turbo:before-visit", this.onVisit)
    window.removeEventListener("beforeunload", this.onUnload)
  }

  snapshot() {
    const form = this.element
    return JSON.stringify(Array.from(form.elements).filter((el) => {
      return el.name && el.name !== "quiz[navigation]" && el.name !== "authenticity_token" &&
        el.type !== "submit" && el.type !== "hidden"
    }).map((el) => [el.name, el.value, el.type === "checkbox" || el.type === "radio" ? el.checked : null]))
  }

  changed(event) {
    const el = event.target
    if (el === this.unsureTarget && el.checked) {
      this.element.querySelectorAll('input[name="quiz[selected_options][]"]').forEach((input) => { input.checked = false })
      if (this.hasOtherTarget) this.otherTarget.value = ""
    } else if (this.hasUnsureTarget && el !== this.unsureTarget &&
      (el.name === "quiz[selected_options][]" || el.name === "quiz[other_text]") &&
      (el.type === "checkbox" ? el.checked : Boolean(el.value.trim()))) {
      this.unsureTarget.checked = false
    }
    this.refresh()
  }

  refresh() {
    const count = this.element.querySelectorAll('input[name="quiz[selected_options][]"]:checked').length
    const dirty = this.snapshot() !== this.original
    if (this.hasCountTarget) {
      this.countTarget.textContent = count > 0 ? `${count} ${count === 1 ? this.oneValue : this.manyValue}` : this.noneValue
    }
    if (this.hasStateTarget) {
      this.stateTarget.dataset.dirty = String(dirty)
      this.stateTarget.textContent = dirty ? this.dirtyValue : this.cleanValue
    }
  }

  submit() { this.submitting = true }

  submitEnd(event) {
    if (!event.detail.success) this.submitting = false
  }

  async beforeVisit(event) {
    if (event.defaultPrevented) return
    const destination = event.detail?.url
    const resume = this.resumeVisit
    this.resumeVisit = null
    if (resume && resume.url === destination && resume.current()) return
    if (this.submitting || this.snapshot() === this.original) return

    event.preventDefault()
    const generation = ++this.visitGeneration
    const doc = this.element.ownerDocument
    if (confirmationPending(doc)) return
    let url
    try { url = new URL(destination, doc.location.href) } catch (_) { return }
    if (typeof destination !== "string" || url.origin !== doc.location.origin ||
        url.username || url.password || !["http:", "https:"].includes(url.protocol)) return

    const snapshot = this.snapshot()
    const source = doc.location.href
    const current = () => this.element.isConnected && this.element.ownerDocument === doc &&
      this.visitGeneration === generation && doc.location.href === source &&
      !this.submitting && this.snapshot() === snapshot
    const dialog = doc.querySelector("dialog.wa-confirm-dialog")
    const approved = await requestConfirmation(doc, {
      kind: "discard",
      title: dialog?.querySelector("#wa-discard-title")?.textContent,
      message: this.leaveValue,
      cancel: dialog?.querySelector("[data-wa-page-dialog-target='keepEditing']")?.textContent,
      approve: dialog?.querySelector("[data-action='wa-page-dialog#confirmDiscard']")?.textContent,
      isCurrent: current
    })
    if (!approved || !current() || typeof window.Turbo?.visit !== "function") return
    const token = { url: url.href, current }
    this.resumeVisit = token
    try { window.Turbo.visit(url.href) }
    finally { if (this.resumeVisit === token) this.resumeVisit = null }
  }

  beforeUnload(event) {
    if (this.submitting || this.snapshot() === this.original) return
    event.preventDefault()
    event.returnValue = ""
  }
}
