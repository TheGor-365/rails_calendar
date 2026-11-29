import { Controller } from "@hotwired/stimulus"

// E2: issue a one-time invitation without leaving the owner's working draft.
// Token is intentionally only held in page memory and disappears on reload.
export default class extends Controller {
  static targets = ["submit", "result", "link", "preview", "download", "status", "recipient", "submitIcon", "submitLabel", "previewTitle", "previewCategory", "previewText", "previewServices", "previewSummary", "previewServiceSection", "editor", "contact"]
  static values = { error: String, issued: String }

  connect() {
    this.recipientChanged()
    this.refreshPreview = this.refreshPreview.bind(this)
    this.revealInvalid = this.revealInvalid.bind(this)
    this.element.addEventListener("input", this.refreshPreview)
    this.element.addEventListener("change", this.refreshPreview)
    this.element.addEventListener("wa:services-updated", this.refreshPreview)
    this.element.addEventListener("invalid", this.revealInvalid, true)
    this.refreshPreview()
  }

  disconnect() {
    this.element.removeEventListener("input", this.refreshPreview)
    this.element.removeEventListener("change", this.refreshPreview)
    this.element.removeEventListener("wa:services-updated", this.refreshPreview)
    this.element.removeEventListener("invalid", this.revealInvalid, true)
  }

  revealInvalid(event) {
    if (this.hasEditorTarget && this.editorTarget.contains(event.target)) this.editorTarget.open = true
  }

  chooseContact(event) {
    if (!this.clearingContact) this.recipientTarget.value = event.target.selectedOptions[0]?.dataset.email || ""
    this.recipientChanged()
  }

  manualRecipient() {
    if (this.hasContactTarget && this.contactTarget.value) {
      this.contactTarget.value = ""
      this.clearingContact = true
      this.contactTarget.dispatchEvent(new Event("change", { bubbles: true }))
      this.clearingContact = false
    }
    this.recipientChanged()
  }

  refreshPreview() {
    if (!this.hasPreviewTitleTarget) return
    const form = this.element
    this.previewTitleTarget.textContent = form.querySelector("#proposal_seed_title")?.value || ""
    this.previewCategoryTarget.textContent = form.querySelector("#proposal_seed_project_type")?.selectedOptions[0]?.textContent || ""
    this.previewTextTarget.textContent = form.querySelector("#proposal_share_preview")?.checked ?
      form.querySelector("#proposal_approved_client_preview")?.value.trim() || "" : ""
    this.previewSummaryTarget.hidden = !this.previewTextTarget.textContent
    this.previewServicesTarget.replaceChildren()
    const selected = Array.from(form.querySelectorAll('input[name="service_version_ids[]"]:checked'))
      .sort((a, b) => Number(a.value) - Number(b.value))
    selected.forEach(input => {
      const item = document.createElement("li")
      const icon = document.createElement("i")
      icon.className = "bi bi-check2-circle"
      icon.setAttribute("aria-hidden", "true")
      const label = document.createElement("span")
      label.textContent = input.closest("label")?.lastElementChild?.textContent || ""
      item.append(icon, label)
      this.previewServicesTarget.append(item)
    })
    this.previewServiceSectionTarget.hidden = !selected.length
  }

  recipientChanged() {
    if (!this.hasRecipientTarget || !this.hasSubmitTarget) return
    const label = this.recipientTarget.value.trim() ? this.submitTarget.dataset.sendLabel : this.submitTarget.dataset.linkLabel
    if (label && this.hasSubmitLabelTarget) this.submitLabelTarget.textContent = label
    if (this.hasSubmitIconTarget) this.submitIconTarget.className = this.recipientTarget.value.trim() ? "bi bi-send" : "bi bi-link-45deg"
  }

  async submit(event) {
    if (!window.fetch || !this.element.reportValidity()) return
    event.preventDefault()
    if (this.submitTarget.disabled || this.issuedSuccessfully) return
    this.submitTarget.disabled = true
    this.statusTarget.textContent = ""
    try {
      const response = await fetch(this.element.action, {
        method: "POST", credentials: "same-origin",
        headers: { "Accept": "application/json" },
        body: new FormData(this.element)
      })
      const data = await response.json()
      if (!response.ok) {
        this.statusTarget.textContent = (data.errors || []).join(". ") || this.errorValue
        return
      }
      this.issuedSuccessfully = true
      if (data.redirect_url) {
        window.location.assign(data.redirect_url)
        return
      }
      const history = document.getElementById("invitation-history-records")
      if (history && typeof data.history_html === "string") {
        // Same-origin server-rendered, escaped partial; no bearer secret in history.
        history.innerHTML = data.history_html
      }
      this.linkTarget.value = data.url
      this.previewTarget.href = data.preview_url
      this.downloadTarget.href = data.export_url
      this.resultTarget.hidden = false
      this.statusTarget.textContent = this.issuedValue
      this.resultTarget.scrollIntoView({ behavior: "smooth", block: "nearest" })
      // Do not reset the form or erase the AI draft; owner can inspect them.
      // One-time token should never be stored in localStorage/sessionStorage.
    } catch (_error) {
      // Network uncertainty: do not retry automatically and risk duplicate invites.
      this.statusTarget.textContent = this.errorValue
    } finally {
      this.submitTarget.disabled = Boolean(this.issuedSuccessfully)
    }
  }

  async copy(event) {
    event.preventDefault()
    if (!this.hasLinkTarget || !this.linkTarget.value) return
    try {
      await navigator.clipboard.writeText(this.linkTarget.value)
    } catch (_error) {
      this.linkTarget.focus()
      this.linkTarget.select()
    }
  }
}
