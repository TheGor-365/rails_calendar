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
    // Fail closed for already-rendered private projections on access loss.
    this.element.querySelectorAll("[data-wa-saved-task-surface]").forEach(node => {
      node.replaceChildren()
      node.removeAttribute("data-wa-saved-task-surface")
    })
    this.feedRevision = null
    this.requestsRevision = null
    this.element.querySelectorAll("[data-wa-badge]").forEach(node => {
      node.textContent = ""
      node.removeAttribute("aria-label")
      node.hidden = true
      node.classList.add("d-none")
    })
  }

  // Existing polling detects a committed change. Fetch only the current
  // authorized page and replace read-only results, never the filter forms.
  // A busy/focused/open region is retried on the next existing refresh.
  async refreshSavedTasks(root, participant, controller) {
    const surface = root.dataset.waSavedTaskSurface
    const library = surface === "library"
    if (!library && surface !== "journal") return
    const selector = library ? ".wa-requests__records" : "#activity-results"
    const region = root.querySelector(selector)
    const form = library ? null : root.querySelector("form.wa-activity-journal__filters")
    const href = location.href
    const requestUrl = new URL(href)
    requestUrl.hash = ""
    if (!library) {
      if (!form) return
      const fields = new FormData(form)
      for (const key of ["q", "kind", "from", "to"]) {
        requestUrl.searchParams.delete(key)
        const value = fields.get(key)
        if (typeof value === "string" && value) requestUrl.searchParams.set(key, value)
      }
    }
    const filters = () => form ? new URLSearchParams(new FormData(form)).toString() : ""
    const filterSnapshot = filters()
    const safe = () => this.connected && !controller.signal.aborted && !this.submitting &&
      document.visibilityState === "visible" && root.isConnected && region?.isConnected &&
      location.href === href && root.dataset.waSavedTaskParticipant === participant &&
      !region.contains(document.activeElement) && !region.querySelector("details[open]") &&
      !document.querySelector("dialog[open]") &&
      !region.hasAttribute("busy") && region.getAttribute("aria-busy") !== "true" &&
      (!form || (form.isConnected && !form.contains(document.activeElement) && filters() === filterSnapshot))
    if (!safe()) return
    const response = await fetch(requestUrl, {
      credentials: "same-origin", cache: "no-store",
      headers: { Accept: "text/html" }, signal: controller.signal
    })
    if (!this.connected || controller.signal.aborted || !root.isConnected) return
    if ([401, 403, 404].includes(response.status) || response.redirected) {
      this.clearBadges()
      return
    }
    if (!response.ok || !response.headers.get("content-type")?.includes("text/html")) return
    const fresh = new DOMParser().parseFromString(await response.text(), "text/html")
    if (!safe()) return
    const next = fresh.querySelector("[data-wa-saved-task-surface]")
    if (!next || next.dataset.waSavedTaskSurface !== surface ||
        next.dataset.waSavedTaskParticipant !== participant) {
      this.clearBadges()
      return
    }
    const replacement = next.querySelector(selector)
    const revision = next.dataset.waSavedTaskRevision
    if (!replacement || !revision) return
    if (library) {
      // Preserve category button identity/focus and the live search/date fields.
      const chips = [...root.querySelectorAll("[data-wa-library-target='chip']")]
      const freshChips = [...next.querySelectorAll("[data-wa-library-target='chip']")]
      const counts = chips.map(chip => [chip.querySelector("strong"),
        freshChips.find(other => other.dataset.kind === chip.dataset.kind)?.querySelector("strong")])
      if (chips.length !== freshChips.length || counts.some(([a, b]) => !a || !b)) return
      for (const [a, b] of counts) a.textContent = b.textContent
    }
    region.replaceChildren(...replacement.childNodes)
    root.dataset.waSavedTaskRevision = revision
    if (library) root.dispatchEvent(new CustomEvent("wa:saved-task-projection-refreshed", { bubbles: true }))
  }

  async refresh() {
    if (!this.connected || this.submitting || !this.hasUrlValue || document.visibilityState !== "visible" || this.abort) return
    this.saveRefreshPending = false
    const controller = new AbortController()
    this.abort = controller
    try {
      const url = new URL(this.urlValue, window.location.origin)
      const savedTasks = this.roleValue === "owner" ? this.element.querySelector("[data-wa-saved-task-surface]") : null
      if (savedTasks) url.searchParams.set("saved_tasks", "1")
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
      if (savedTasks && typeof data.saved_tasks_revision === "string" &&
          data.saved_tasks_revision !== savedTasks.dataset.waSavedTaskRevision) {
        await this.refreshSavedTasks(savedTasks, url.searchParams.get("participant"), controller)
      }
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
