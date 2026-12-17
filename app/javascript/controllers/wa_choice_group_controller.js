import { Controller } from "@hotwired/stimulus"

// Native choice semantics and optional assessment controls; no network or auto-submit.
export default class extends Controller {
  static targets = ["bulk"]

  connect() {
    this.sync(false)
    if (this.hasBulkTarget) this.bulkTarget.hidden = false
  }

  choices(kind) {
    return Array.from(this.element.querySelectorAll('input[data-wa-choice-kind]'))
      .filter(input => input.dataset.waChoiceKind === kind && !input.disabled)
  }

  changed(event) {
    const input = event.target
    if (!input.matches?.('input[data-wa-choice-kind]')) return
    if (input.checked && input.type === "checkbox") {
      const others = input.dataset.waChoiceKind === "sentinel" ?
        [...this.choices("concrete"), ...this.choices("sentinel")].filter(other => other !== input) :
        this.choices("sentinel")
      others.forEach(other => { other.checked = false })
    }
    this.sync(true)
  }

  bulk() {
    const inputs = this.choices("concrete").filter(input => input.type === "checkbox")
    if (!inputs.length) return
    const select = !inputs.every(input => input.checked)
    const changed = inputs.find(input => input.checked !== select)
    inputs.forEach(input => { input.checked = select })
    if (select) this.choices("sentinel").forEach(input => { input.checked = false })
    this.sync(true)
    // One native change event for existing direct/embedded dirty tracking.
    changed?.dispatchEvent(new Event("change", { bubbles: true }))
  }

  sync(clearDeselected) {
    this.choices("concrete").forEach(input => {
      const row = input.closest("[data-wa-choice-row]")
      const assessment = row?.querySelector("[data-wa-choice-assessment]")
      if (assessment?.matches("select")) {
        if (clearDeselected && !input.checked) assessment.value = ""
        assessment.disabled = !input.checked
        assessment.dispatchEvent(new Event("rc-select:sync"))
      } else if (assessment) {
        const radios = [...assessment.querySelectorAll('input[type="radio"]')]
        if (clearDeselected && !input.checked) {
          radios.forEach(radio => { radio.checked = radio.value === "" })
        }
        radios.forEach(radio => { radio.disabled = !input.checked })
      }
      const condition = row?.querySelector("textarea[data-wa-choice-condition]")
      if (condition) {
        if (clearDeselected && !input.checked) condition.value = ""
        condition.disabled = !input.checked
      }
    })
    if (!this.hasBulkTarget) return
    const inputs = this.choices("concrete").filter(input => input.type === "checkbox")
    const count = inputs.filter(input => input.checked).length
    const all = count > 0 && count === inputs.length
    const label = all ? this.bulkTarget.dataset.clearLabel : this.bulkTarget.dataset.selectLabel
    this.bulkTarget.setAttribute("aria-pressed", all ? "true" : count ? "mixed" : "false")
    this.bulkTarget.setAttribute("aria-label", label)
    const caption = this.bulkTarget.querySelector(".rc-action-label")
    if (caption) caption.textContent = label
  }
}
