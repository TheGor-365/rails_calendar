import { Controller } from "@hotwired/stimulus"

// Visible-page, read-only synchronization; never replace forms or main content.
export default class extends Controller {
  static values = { url: String, role: String }
  connect() {
    this.embedded = window.self !== window.top
    if (this.embedded && (!this.embeddedFrame() || this.roleValue !== "owner" ||
        !this.element.querySelector("[data-wa-saved-task-surface], [data-wa-live-notifications]"))) return
    // A disconnected generation must not block a new page's initial read.
    this.abort?.abort()
    this.abort = null
    this.connected = true
    this.feedRevision = null
    this.requestsRevision = null
    this.submitting = false
    this.saveRefreshPending = false
    this.onSavedTask = () => {
      if (!this.connected || this.roleValue !== "owner") return
      this.requestRefresh()
    }
    window.addEventListener("wa:saved-task-committed", this.onSavedTask)
    this.startSubmit = () => { this.submitting = true; this.abort?.abort() }
    this.endSubmit = () => { this.submitting = false; this.requestRefresh() }
    this.onFocus = () => this.requestRefresh()
    this.refresh = this.refresh.bind(this)
    this.visibilityChanged = this.visibilityChanged.bind(this)
    document.addEventListener("visibilitychange", this.visibilityChanged)
    window.addEventListener("focus", this.onFocus)
    this.element.addEventListener("turbo:submit-start", this.startSubmit)
    this.element.addEventListener("turbo:submit-end", this.endSubmit)
    if (this.embedded) {
      // Only the actual same-origin parent can request a read or revoke the view.
      // No record data, URLs or credentials travel in these messages.
      this.onEmbeddedSignal = event => {
        if (event.origin !== location.origin || event.source !== window.parent || !this.embeddedFrame()) return
        if (event.data?.type === "wa:embedded-projection-denied") {
          this.saveRefreshPending = false
          this.abort?.abort()
          this.clearBadges()
        } else if (event.data?.type === "wa:embedded-projection-tick") this.refresh()
      }
      window.addEventListener("message", this.onEmbeddedSignal)
    } else this.timer = window.setInterval(this.refresh, 20000)
    this.refresh()
  }

  disconnect() {
    if (!this.connected) return
    this.connected = false
    if (this.onEmbeddedSignal) window.removeEventListener("message", this.onEmbeddedSignal)
    this.saveRefreshPending = false
    if (this.onSavedTask) window.removeEventListener("wa:saved-task-committed", this.onSavedTask)
    window.clearInterval(this.timer)
    this.abort?.abort()
    this.abort = null
    document.removeEventListener("visibilitychange", this.visibilityChanged)
    window.removeEventListener("focus", this.onFocus)
    this.element.removeEventListener("turbo:submit-start", this.startSubmit)
    this.element.removeEventListener("turbo:submit-end", this.endSubmit)
  }

  embeddedFrame() {
    try {
      const frame = window.frameElement
      return frame?.hasAttribute("data-wa-embedded-page") &&
        frame.closest("dialog.wa-page-dialog[open]") &&
        frame.contentDocument === document ? frame : null
    } catch (_) { return null }
  }

  activePage() {
    return document.visibilityState === "visible" && (!this.embedded || Boolean(this.embeddedFrame()))
  }

  embeddedBusy() {
    if (!this.embedded) return false
    const frame = this.embeddedFrame()
    return !frame || frame.dataset.waDirty === "true" || frame.dataset.waSubmitting === "true" ||
      Boolean(frame.ownerDocument.querySelector("dialog.wa-confirm-dialog[open]"))
  }

  signalEmbedded(type) {
    if (this.embedded || this.roleValue !== "owner") return
    const frame = this.element.querySelector("dialog.wa-page-dialog[open] iframe[data-wa-embedded-page]")
    try {
      if (frame?.contentDocument?.location.origin === location.origin) {
        frame.contentWindow.postMessage({ type }, location.origin)
      }
    } catch (_) { /* A navigated or inaccessible frame is not an active projection. */ }
  }

  // Explicit invalidations must survive a concurrent request. Coalesce them
  // into one fresh authorized read; the periodic poll stays non-interrupting.
  requestRefresh() {
    if (!this.connected) return
    this.saveRefreshPending = true
    if (this.abort) this.abort.abort()
    else this.refresh()
  }

  visibilityChanged() {
    if (document.visibilityState === "visible") this.requestRefresh()
    else this.abort?.abort()
  }

  clearBadges() {
    this.signalEmbedded("wa:embedded-projection-denied")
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

  // Calendar keeps its navigation, scroll containers, and creation controller.
  // Only replace server-rendered read projections after checking interaction
  // state both before and after the read; a deferred revision is retried.
  async refreshCalendar(root, participant, controller) {
    const surface = root.dataset.waSavedTaskSurface
    const view = root.dataset.waSavedTaskView
    const regions = {
      "calendar-month": [".ws-overview", ".calendar-grid", "#month-events", ".wa-calendar-activity"],
      "calendar-day": ["#calendar-day-summary", ".rc-time-axis", ".rc-day-canvas", ".wa-calendar-activity"],
      "calendar-hour": ["#calendar-hour-summary", ".surface-panel"]
    }[surface]
    if (!regions || !view) return
    const href = location.href
    const requestUrl = new URL(href)
    requestUrl.hash = ""
    // Pin the displayed interval even if the original route defaulted to today.
    if (surface === "calendar-month") requestUrl.searchParams.set("start_date", view)
    else {
      const [date, hour] = view.split(":")
      requestUrl.searchParams.set("date", date)
      if (surface === "calendar-hour") requestUrl.searchParams.set("hour", hour)
    }
    const safe = () => this.connected && !controller.signal.aborted && !this.submitting &&
      this.activePage() && !this.embeddedBusy() && root.isConnected && location.href === href &&
      root.dataset.waSavedTaskParticipant === participant && root.dataset.waSavedTaskView === view &&
      !root.contains(document.activeElement) && !root.querySelector("details[open]") &&
      !document.querySelector("dialog[open]") && !root.querySelector("[popover]:popover-open") &&
      !root.querySelector("[data-wa-calendar-create-target='submit']:disabled") &&
      !root.querySelector("turbo-frame[busy], [aria-busy='true']")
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
    if (!this.connected || controller.signal.aborted || !root.isConnected || location.href !== href) return
    const next = fresh.querySelector("[data-wa-saved-task-surface]")
    if (!next || next.dataset.waSavedTaskSurface !== surface ||
        next.dataset.waSavedTaskParticipant !== participant) {
      this.clearBadges()
      return
    }
    const revision = next.dataset.waSavedTaskRevision
    if (!revision || next.dataset.waSavedTaskView !== view || !safe()) return
    const replacements = regions.map(selector => [root.querySelector(selector), next.querySelector(selector)])
    if (replacements.some(([current, replacement]) => !current || !replacement)) return
    // The optional recap can appear or disappear; its agenda anchor stays.
    const recap = surface === "calendar-day" ? root.querySelector(".wa-calendar-day-recap") : null
    const freshRecap = surface === "calendar-day" ? next.querySelector(".wa-calendar-day-recap") : null
    const agenda = surface === "calendar-day" ? root.querySelector(".rc-agenda") : null
    if (surface === "calendar-day" && !agenda) return
    const scroll = root.querySelector(".calendar-scroll-region, .rc-day-scroll")
    const offset = scroll ? { left: scroll.scrollLeft, top: scroll.scrollTop } : null
    const pageOffset = { left: window.scrollX, top: window.scrollY }
    for (const [current, replacement] of replacements) {
      if (current.isEqualNode(replacement)) continue
      if (current.matches(".rc-day-canvas")) {
        current.style.setProperty("--rc-max-lanes", replacement.style.getPropertyValue("--rc-max-lanes"))
      }
      current.replaceChildren(...replacement.childNodes)
    }
    if (recap && freshRecap) {
      if (!recap.isEqualNode(freshRecap)) recap.replaceChildren(...freshRecap.childNodes)
    } else if (recap) recap.remove()
    else if (freshRecap) agenda.before(freshRecap)
    if (scroll && offset) scroll.scrollTo({ ...offset, behavior: "instant" })
    window.scrollTo({ ...pageOffset, behavior: "instant" })
    root.dataset.waSavedTaskRevision = revision
  }

  // Existing polling detects a committed change. Fetch only the current
  // authorized page and replace read-only results, never the filter forms.
  // A busy/focused/open region is retried on the next existing refresh.
  // Workspace already uses canonical read-only sections. Keep their outer
  // nodes, banner, onboarding, consultation panel and dock untouched.
  async refreshWorkspace(root, participant, controller) {
    const href = location.href
    const requestUrl = new URL(href)
    requestUrl.hash = ""
    const selectors = [
      ".ws-hub-metric:nth-child(2)", ".ws-hub-metric:nth-child(3)",
      "[aria-labelledby='owner-invitation-drafts-heading']",
      "[aria-labelledby='ws-outgoing']", "[aria-labelledby='ws-intakes']"
    ]
    const regions = selectors.map(selector => root.querySelector(selector))
    if (regions.some(region => !region)) return
    const safe = () => this.connected && !controller.signal.aborted && !this.submitting &&
      this.activePage() && !this.embeddedBusy() && root.isConnected && location.href === href &&
      root.dataset.waSavedTaskParticipant === participant &&
      !document.querySelector("dialog[open]") &&
      regions.every(region => region.isConnected && root.contains(region) &&
        !region.contains(document.activeElement) && !region.querySelector("details[open], [aria-busy='true'], [popover]:popover-open"))
    if (!safe()) return
    const response = await fetch(requestUrl, {
      credentials: "same-origin", cache: "no-store",
      headers: { Accept: "text/html" }, signal: controller.signal
    })
    if (!this.connected || controller.signal.aborted || !root.isConnected || location.href !== href) return
    if ([401, 403, 404].includes(response.status) || response.redirected) {
      this.clearBadges()
      return
    }
    if (!response.ok || !response.headers.get("content-type")?.includes("text/html")) return
    const fresh = new DOMParser().parseFromString(await response.text(), "text/html")
    if (!safe()) return
    const next = fresh.querySelector("[data-wa-saved-task-surface='workspace']")
    if (!next || next.dataset.waSavedTaskParticipant !== participant) {
      this.clearBadges()
      return
    }
    const replacements = selectors.map(selector => next.querySelector(selector))
    const revision = next.dataset.waSavedTaskRevision
    if (!revision || replacements.some(region => !region)) return
    const offset = { left: window.scrollX, top: window.scrollY }
    regions.forEach((region, index) => {
      const replacement = replacements[index]
      if (!region.isEqualNode(replacement)) region.replaceChildren(...replacement.childNodes)
    })
    window.scrollTo({ ...offset, behavior: "instant" })
    root.dataset.waSavedTaskRevision = revision
  }

  async refreshSavedTasks(root, participant, controller) {
    const surface = root.dataset.waSavedTaskSurface
    if (surface?.startsWith("calendar-")) return this.refreshCalendar(root, participant, controller)
    if (surface === "workspace") return this.refreshWorkspace(root, participant, controller)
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
      this.activePage() && !this.embeddedBusy() && root.isConnected && region?.isConnected &&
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
    if (!this.connected || this.submitting || !this.hasUrlValue || !this.activePage() || this.abort) return
    this.signalEmbedded("wa:embedded-projection-tick")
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
      if (controller.signal.aborted || !this.connected || !this.activePage()) return
      if (data.role !== this.roleValue) { this.clearBadges(); return }
      if (feed && feed.isConnected && !this.submitting && !this.embeddedBusy() &&
          !feed.contains(document.activeElement) && !document.querySelector("dialog[open]") &&
          typeof data.notifications?.html === "string") {
        feed.innerHTML = data.notifications.html
        this.feedRevision = data.notifications.revision
      }
      if (requests && requests.isConnected && !this.submitting && !this.embeddedBusy() && !requests.contains(document.activeElement) &&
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
      if (savedTasks && typeof data.saved_tasks_revision !== "string") {
        this.clearBadges()
        return
      }
      if (savedTasks && data.saved_tasks_revision !== savedTasks.dataset.waSavedTaskRevision) {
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
