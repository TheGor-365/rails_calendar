import { Controller } from "@hotwired/stimulus"

// Shared read-only one-card navigation. No network or persistence.
// Without JS all authorized sections remain readable.
export default class extends Controller {
  static targets = ["section"]
  static values = { label: String, previous: String, next: String }

  connect() {
    this.cleanup()
    if (this.sectionTargets.length < 2) return
    this.index = 0
    const nav = document.createElement("nav")
    nav.className = "wa-inv-workspace__reader-nav"
    nav.setAttribute("aria-label", this.labelValue)
    this.previous = this.button("chevron-left", this.previousValue, () => this.show(this.index - 1))
    this.next = this.button("chevron-right", this.nextValue, () => this.show(this.index + 1))
    this.position = document.createElement("span")
    this.position.className = "wa-inv-workspace__reader-position"
    this.position.setAttribute("aria-live", "polite")
    nav.append(this.previous, this.position, this.next)
    const details = document.createElement("details")
    details.className = "wa-inv-workspace__info wa-inv-workspace__reader-index"
    details.dataset.controller = "wa-accordion"
    const summary = document.createElement("summary")
    summary.dataset.action = "click->wa-accordion#toggle"
    summary.append(this.icon("list-ul"), this.text("span", this.labelValue))
    const index = document.createElement("div")
    index.className = "wa-record-list"
    index.setAttribute("data-wa-accordion-target", "content")
    this.links = this.sectionTargets.map((section, i) => {
      const title = section.querySelector(".wa-inv-workspace__requirement-title")?.textContent.trim() || String(i + 1)
      const row = document.createElement("button")
      row.type = "button"
      row.className = "wa-record-row"
      const tile = document.createElement("span")
      tile.className = "wa-record-row__icon"
      tile.append(this.icon("file-earmark-text"))
      const label = this.text("span", title)
      label.className = "wa-record-row__title"
      const arrow = this.icon("chevron-right")
      arrow.classList.add("wa-record-row__arrow")
      row.append(tile, label, arrow)
      row.addEventListener("click", () => {
        this.show(i)
        if (details.open) summary.click()
        summary.focus({ preventScroll: true })
      })
      index.append(row)
      return row
    })
    details.append(summary, index)
    this.toolbar = document.createElement("div")
    this.toolbar.className = "wa-inv-workspace__reader-toolbar"
    const steps = document.createElement("nav")
    steps.className = "wa-card-steps"
    steps.setAttribute("aria-label", this.labelValue)
    this.steps = this.sectionTargets.map((section, i) => {
      const title = section.querySelector(".wa-inv-workspace__requirement-title")?.textContent.trim() || String(i + 1)
      const state = section.querySelector("[data-requirement-status]")
      const button = document.createElement("button")
      button.type = "button"
      button.className = "ws-owner-step wa-card-step"
      button.dataset.cardState = "source"
      const number = this.text("span", String(i + 1))
      number.className = "ws-owner-step-number"
      const labels = document.createElement("span")
      labels.append(this.text("strong", title), this.text("small", state?.textContent.trim() || ""))
      button.append(number, labels)
      button.addEventListener("click", () => this.show(i))
      steps.append(button)
      return button
    })
    this.toolbar.append(nav, steps, details)
    this.element.prepend(this.toolbar)
    this.show(0)
    this.beforeCache = () => this.cleanup()
    document.addEventListener("turbo:before-cache", this.beforeCache)
  }

  icon(name) {
    const icon = document.createElement("i")
    icon.className = "bi bi-" + name
    icon.setAttribute("aria-hidden", "true")
    return icon
  }

  text(tag, value) {
    const node = document.createElement(tag)
    node.textContent = value
    return node
  }

  button(icon, label, activate) {
    const button = document.createElement("button")
    button.type = "button"
    button.className = "rc-action rc-action--quiet"
    button.setAttribute("aria-label", label)
    button.title = label
    button.append(this.icon(icon))
    button.addEventListener("click", activate)
    return button
  }

  show(i) {
    if (i < 0 || i >= this.sectionTargets.length) return
    this.index = i
    this.sectionTargets.forEach((section, j) => {
      section.hidden = j !== i
      this.links[j].setAttribute("aria-current", j === i ? "step" : "false")
      this.steps[j].setAttribute("aria-current", j === i ? "step" : "false")
    })
    this.previous.disabled = i === 0
    this.next.disabled = i === this.sectionTargets.length - 1
    this.position.textContent = String(i + 1) + " / " + String(this.sectionTargets.length)
  }

  cleanup() {
    this.element.querySelector(":scope > .wa-inv-workspace__reader-toolbar")?.remove()
    this.sectionTargets.forEach(section => { section.hidden = false })
  }

  disconnect() {
    if (this.beforeCache) document.removeEventListener("turbo:before-cache", this.beforeCache)
    this.cleanup()
  }
}
