import { Controller } from "@hotwired/stimulus"

// Visible-page, read-only synchronization; never replace forms or main content.
export default class extends Controller {
  static values = { url: String, role: String }
  connect() {
    if (window.self !== window.top) return
    this.connected = true
    this.feedRevision = null
    this.requestsRevision = null
    this.submitting = false
    this.saveRefreshPending = false
    this.onSavedTask = () => {
      if (!this.connected || this.roleValue !== "owner") return
      this.saveRefreshPending = true
      // Never apply a response captured before the canonical commit.
      // The aborted request's finally block starts one fresh read.
      if (this.abort) this.abort.abort()
      else this.refresh()
    }
    window.addEventListener("wa:saved-task-committed", this.onSavedTask)
    this.startSubmit = () => { this.submitting = true; this.abort?.abort() }
    this.endSubmit = () => { this.submitting = false; this.refresh() }
    this.refresh = this.refresh.bind(this)
    this.visibilityChanged = this.visibilityChanged.bind(this)
    document.addEventListener("visibilitychange", this.visibilityChanged)
    window.addEventListener("focus", this.refresh)
    this.element.addEventListener("turbo:submit-start", this.startSubmit)
    this.element.addEventListener("turbo:submit-end", this.endSubmit)
    this.timer = window.setInterval(this.refresh, 20000)
    this.refresh()
  }

  disconnect() {
    this.connected = false
    this.saveRefreshPending = false
    if (this.onSavedTask) window.removeEventListener("wa:saved-task-committed", this.onSavedTask)
    window.clearInterval(this.timer)
    this.abort?.abort()
    document.removeEventListener("visibilitychange", this.visibilityChanged)
    window.removeEventListener("focus", this.refresh)
    this.element.removeEventListener("turbo:submit-start", this.startSubmit)
    this.element.removeEventListener("turbo:submit-end", this.endSubmit)
  }

  visibilityChanged() {
    if (document.visibilityState === "visible") this.refresh()
    else this.abort?.abort()
  }

  clearBadges() {
    this.element.querySelectorAll("[data-wa-live-notifications], [data-wa-live-requests]").forEach(node => node.replaceChildren())
    this.feedRevision = null
    this.requestsRevision = null
    this.element.querySelectorAll("[data-wa-badge]").forEach(node => {
      node.textContent = ""
      node.removeAttribute("aria-label")
      node.hidden = true
      node.classList.add("d-none")
    })
  }

  async refresh() {
    if (!this.connected || this.submitting || !this.hasUrlValue || document.visibilityState !== "visible" || this.abort) return
    this.saveRefreshPending = false
    const controller = new AbortController()
    this.abort = controller
    try {
      const url = new URL(this.urlValue, window.location.origin)
      const feed = this.element.querySelector("[data-wa-live-notifications]")
      if (feed) {
        url.searchParams.set("notifications", feed.dataset.waLiveNotifications)
        if (this.feedRevision) url.searchParams.set("notifications_revision", this.feedRevision)
      }
      const requests = this.element.querySelector("[data-wa-live-requests]")
      if (requests) {
        url.searchParams.set("requests", requests.dataset.waLiveRequests)
        if (this.requestsRevision) url.searchParams.set("requests_revision", this.requestsRevision)
      }
      const response = await fetch(url, {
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
      if (feed && feed.isConnected && !this.submitting && !feed.contains(document.activeElement) &&
          typeof data.notifications?.html === "string") {
        feed.innerHTML = data.notifications.html
        this.feedRevision = data.notifications.revision
      }
      if (requests && requests.isConnected && !this.submitting && !requests.contains(document.activeElement) &&
          !requests.querySelector("details[open]") && typeof data.requests?.html === "string") {
        requests.innerHTML = data.requests.html
        this.requestsRevision = data.requests.revision
        requests.dispatchEvent(new CustomEvent("wa:requests-refreshed", { bubbles: true }))
      }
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
      if (this.abort === controller) {
        this.abort = null
        if (this.saveRefreshPending) this.refresh()
      }
    }
  }
}
