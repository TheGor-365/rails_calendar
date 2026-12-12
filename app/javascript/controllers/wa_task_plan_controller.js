import { Controller } from "@hotwired/stimulus"
import { requestConfirmation } from "../lib/wa_confirmation"

// Free preview only; server owns the signed review and all authorization.
export default class extends Controller {
  static targets = ["brief", "review", "region", "status"]
  static values = { failure: String, title: String, approve: String, cancel: String }

  connect() {
    this.busy = false
    this.paidPending = false
    this.beforeCache = () => { this.abort?.abort(); this.regionTarget.replaceChildren() }
    document.addEventListener("turbo:before-cache", this.beforeCache)
  }

  disconnect() {
    this.abort?.abort()
    this.animation?.cancel()
    document.removeEventListener("turbo:before-cache", this.beforeCache)
  }

  async replacePreview(content) {
    const region = this.regionTarget
    const start = region.getBoundingClientRect().height
    this.animation?.cancel()
    const reduce = matchMedia("(prefers-reduced-motion: reduce)").matches
    const closing = !content.length && start > 0
    if (closing) region.inert = true
    else {
      region.inert = false
      region.replaceChildren(...content)
    }
    const height = closing ? 0 : region.getBoundingClientRect().height
    if (!reduce && region.animate && (start || height)) {
      const animation = region.animate(
        [{ height: start + "px", opacity: start ? 1 : 0 }, { height: height + "px", opacity: closing ? 0 : 1 }],
        { duration: 220, easing: "cubic-bezier(.22,.74,.24,1)", fill: "both" })
      this.animation = animation
      region.style.overflow = "hidden"
      await animation.finished.catch(() => {})
      if (this.animation !== animation) return
      if (closing) region.replaceChildren()
      animation.cancel()
      region.style.removeProperty("overflow")
      this.animation = null
    } else if (closing) region.replaceChildren()
    region.inert = false
  }

  async review(event) {
    event.preventDefault()
    if (this.busy || this.paidPending) return
    const form = event.currentTarget
    if (!form.reportValidity()) return
    this.busy = true
    this.reviewTarget.disabled = true
    this.briefTarget.readOnly = true
    this.statusTarget.textContent = ""
    const frame = window.frameElement
    if (frame?.hasAttribute("data-wa-embedded-page")) frame.dataset.waSubmitting = "true"
    this.abort = new AbortController()
    try {
      const response = await fetch(form.action, {
        method: "POST", credentials: "same-origin", body: new FormData(form),
        headers: { Accept: "text/html" }, signal: this.abort.signal
      })
      if (response.redirected || ![200, 409, 422, 429].includes(response.status)) throw new Error("Review unavailable")
      const parsed = new DOMParser().parseFromString(await response.text(), "text/html")
      const incoming = parsed.querySelector("[data-wa-task-plan-target='region']")
      if (!incoming || !this.element.isConnected) throw new Error("Review unavailable")
      // The server response has arrived. Unlock editing before the preview
      // becomes visible, not after its entrance animation. An edit during
      // entrance must invalidate the signed preview and remain dirty.
      const reviewedBrief = this.briefTarget.value
      this.briefTarget.readOnly = false
      await this.replacePreview([...incoming.children].map(node => document.importNode(node, true)))
      if (response.ok && frame && this.briefTarget.value === reviewedBrief &&
          this.regionTarget.querySelector("#task-plan-confirm") && !this.regionTarget.inert) {
        const dialog = this.application.getControllerForElementAndIdentifier(document.body, "wa-page-dialog")
        dialog?.dirtyForms?.delete(form)
        dialog?.publishFormState()
      }
    } catch (error) {
      if (error.name !== "AbortError" && this.element.isConnected) {
        await this.replacePreview([])
        this.statusTarget.textContent = this.failureValue
      }
    } finally {
      this.busy = false
      if (this.element.isConnected) {
        this.reviewTarget.disabled = false
        this.briefTarget.readOnly = false
      }
      if (frame?.hasAttribute("data-wa-embedded-page")) frame.dataset.waSubmitting = "false"
    }
  }

  edited() {
    if (this.regionTarget.querySelector("#task-plan-confirm") && !this.regionTarget.inert) this.replacePreview([])
  }

  cancel(event) {
    event.preventDefault()
    if (!this.busy && !this.paidPending) {
      this.replacePreview([])
      this.briefTarget.focus()
    }
  }

  async paid(event) {
    event.preventDefault()
    if (this.busy || this.paidPending) return
    const form = event.currentTarget
    const button = form.querySelector("button[type=submit]")
    if (!button || button.disabled) return
    this.paidPending = true
    const current = () => form.isConnected && !button.disabled && !this.busy &&
      form.elements.brief.value === this.briefTarget.value.trim()
    const frame = window.frameElement
    if (frame?.hasAttribute("data-wa-embedded-page")) frame.dataset.waSubmitting = "true"
    try {
      const approved = await requestConfirmation(document, {
        kind: "paid", title: this.titleValue, message: form.dataset.taskPlanMessage,
        approve: this.approveValue, cancel: this.cancelValue, isCurrent: current
      })
      if (!approved || !current()) return
      form.elements.share_approved.value = "1"
      form.elements.paid_consent.value = "1"
      button.disabled = true
      HTMLFormElement.prototype.submit.call(form)
    } finally {
      if (!button.disabled) {
        this.paidPending = false
        if (frame?.hasAttribute("data-wa-embedded-page")) frame.dataset.waSubmitting = "false"
      }
    }
  }
}
