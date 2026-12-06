import { Controller } from "@hotwired/stimulus"
import { printDocumentPaper } from "../lib/wa_document_print"

// Download only the exact text already authorized and rendered by the server.
// No network request, regenerated document, persisted edit or new disclosure.
export default class extends Controller {
  static targets = ["source", "button"]
  static values = { filename: String }

  connect() {
    this.buttonTarget.disabled = !this.hasSourceTarget || !this.hasFilenameValue
  }

  disconnect() {
    if (this.hasButtonTarget) this.buttonTarget.disabled = true
  }

  print() {
    printDocumentPaper(this.element)
  }

  download() {
    if (!this.hasSourceTarget || !this.hasFilenameValue) return
    const blob = new Blob([this.sourceTarget.textContent], { type: "text/plain;charset=utf-8" })
    const url = URL.createObjectURL(blob)
    const link = document.createElement("a")
    link.href = url
    link.download = this.filenameValue
    document.body.append(link)
    try {
      link.click()
    } finally {
      link.remove()
      window.setTimeout(() => URL.revokeObjectURL(url), 1000)
    }
  }
}
