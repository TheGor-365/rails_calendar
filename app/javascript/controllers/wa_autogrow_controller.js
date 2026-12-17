import { Controller } from "@hotwired/stimulus"

// Opt-in progressive enhancement. The native textarea remains the source of
// truth for form submission, validation, content and Turbo history snapshots.
export default class extends Controller {
  static values = { counterId: String, smooth: Boolean }

  connect() {
    this.onViewportResize = () => this.resize()
    this.onBeforeCache = () => this.resetSizing()

    window.addEventListener("resize", this.onViewportResize)
    document.addEventListener("turbo:before-cache", this.onBeforeCache)
    this.resize()
  }

  disconnect() {
    window.removeEventListener("resize", this.onViewportResize)
    document.removeEventListener("turbo:before-cache", this.onBeforeCache)
    this.resetSizing()
  }

  resize() {
    const input = this.element
    if (!(input instanceof HTMLTextAreaElement)) return

    // Always recompute from the content, including pasted text, undo, input
    // reductions and pre-filled error forms. Respect the CSS viewport cap.
    const oldHeight = input.getBoundingClientRect().height
    // The dock inherits interpolate-size: allow-keywords. Measuring "auto"
    // with an active height transition can read the previous animated height
    // instead of the intrinsic content size, especially when clearing text.
    // Suspend transitions only for the measurement and starting geometry.
    const transition = input.style.getPropertyValue("transition")
    const priority = input.style.getPropertyPriority("transition")
    input.style.setProperty("transition", "none", "important")
    let targetHeight, contentHeight
    try {
      input.style.height = "auto"
      input.style.overflowY = "hidden"
      const style = getComputedStyle(input)
      const pixels = value => Number.parseFloat(value) || 0
      const borders = pixels(style.borderTopWidth) + pixels(style.borderBottomWidth)
      const padding = pixels(style.paddingTop) + pixels(style.paddingBottom)
      const adjustment = style.boxSizing === "border-box" ? borders : -padding
      const minimum = pixels(style.minHeight)
      const limit = Number.parseFloat(style.maxHeight)
      contentHeight = Math.max(input.scrollHeight + adjustment, minimum)
      targetHeight = Number.isFinite(limit) ? Math.min(contentHeight, limit) : contentHeight
      const startHeight = style.boxSizing === "border-box" ? oldHeight : oldHeight - borders - padding
      const animate = this.smoothValue && oldHeight > 0 && Math.abs(startHeight - targetHeight) > 1 &&
        !window.matchMedia("(prefers-reduced-motion: reduce)").matches
      input.style.height = `${animate ? Math.max(0, startHeight) : targetHeight}px`
      // Commit the numeric starting size before restoring the author's CSS.
      void input.offsetHeight
    } finally {
      if (transition) input.style.setProperty("transition", transition, priority)
      else input.style.removeProperty("transition")
    }
    input.style.height = `${targetHeight}px`
    input.style.overflowY = contentHeight > targetHeight ? "auto" : "hidden"

    if (this.hasCounterIdValue) {
      const counter = document.getElementById(this.counterIdValue)
      if (counter) {
        const max = input.maxLength >= 0 ? input.maxLength : ""
        counter.textContent = max ? `${input.value.length} / ${max}` : String(input.value.length)
      }
    }
  }

  resetSizing() {
    if (!(this.element instanceof HTMLTextAreaElement)) return
    this.element.style.removeProperty("height")
    this.element.style.removeProperty("overflow-y")
  }
}
