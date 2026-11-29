import { Controller } from "@hotwired/stimulus"

// Visible-page, read-only synchronization; never replace forms or main content.
export default class extends Controller {
  static values = { url: String, role: String }
  connect() {
    if (window.self !== window.top) return
    this.connected = true
    this.refresh = this.refresh.bind(this)
    this.visibilityChanged = this.visibilityChanged.bind(this)
    document.addEventListener("visibilitychange", this.visibilityChanged)
    window.addEventListener("focus", this.refresh)
    this.element.addEventListener("turbo:submit-end", this.refresh)
    this.timer = window.setInterval(this.refresh, 20000)
    this.refresh()
  }

  disconnect() {
    this.connected = false
    window.clearInterval(this.timer)
    this.abort?.abort()
    document.removeEventListener("visibilitychange", this.visibilityChanged)
    window.removeEventListener("focus", this.refresh)
    this.element.removeEventListener("turbo:submit-end", this.refresh)
  }

  visibilityChanged() {
    if (document.visibilityState === "visible") this.refresh()
    else this.abort?.abort()
  }

  clearBadges() {
    this.element.querySelectorAll("[data-wa-badge]").forEach(node => {
      node.textContent = ""
      node.removeAttribute("aria-label")
      node.hidden = true
      node.classList.add("d-none")
    })
  }

  async refresh() {
    if (!this.connected || !this.hasUrlValue || document.visibilityState !== "visible" || this.abort) return
    const controller = new AbortController()
    this.abort = controller
    try {
      const response = await fetch(this.urlValue, {
        credentials: "same-origin", cache: "no-store",
        headers: { Accept: "application/json" }, signal: controller.signal
      })
      if (controller.signal.aborted || !this.connected) return
      if ([401, 403, 404].includes(response.status) || response.redirected) {
        this.clearBadges()
        return
      }
      if (!response.ok) return
      const data = await response.json()
      if (controller.signal.aborted || !this.connected) return
      if (data.role !== this.roleValue) { this.clearBadges(); return }
      this.element.querySelectorAll("[data-wa-badge]").forEach(node => {
        const badge = data.badges?.[node.dataset.waBadge]
        if (!badge || !Number.isInteger(badge.count) || badge.count < 0) return
        node.textContent = badge.text
        node.setAttribute("aria-label", badge.label)
        node.hidden = badge.count === 0
        node.classList.toggle("d-none", badge.count === 0)
      })
    } catch (_) {
      // Retain last confirmed snapshot on failure. Never retry a write.
    } finally {
      if (this.abort === controller) this.abort = null
    }
  }
}
