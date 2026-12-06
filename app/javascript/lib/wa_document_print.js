// Print only the selected, already authorized semantic projection.
export function printDocumentPaper(paper) {
  if (!paper?.matches(".wa-inv-workspace__paper") || typeof window.print !== "function") return
  if (document.body.classList.contains("wa-document-printing")) return
  const sheet = document.createElement("article")
  sheet.className = "wa-document-print-sheet"
  sheet.setAttribute("aria-hidden", "true")
  for (const child of paper.children) {
    if (!child.matches(".wa-inv-workspace__document-title, .wa-inv-workspace__paper-digest, .wa-inv-workspace__paper-section")) continue
    const copy = child.cloneNode(true)
    copy.querySelectorAll("pre, [hidden], button, input, textarea, select, form, a, [data-approved-client-document]").forEach(node => node.remove())
    sheet.append(copy)
  }
  if (!sheet.querySelector(".wa-inv-workspace__paper-section")) return
  const cleanup = () => {
    sheet.remove()
    document.body.classList.remove("wa-document-printing")
    window.removeEventListener("afterprint", cleanup)
    window.removeEventListener("pagehide", cleanup)
    document.removeEventListener("turbo:before-cache", cleanup)
  }
  window.addEventListener("afterprint", cleanup)
  window.addEventListener("pagehide", cleanup)
  document.addEventListener("turbo:before-cache", cleanup)
  document.body.append(sheet)
  document.body.classList.add("wa-document-printing")
  try {
    window.print()
  } catch (error) {
    cleanup()
    throw error
  }
}
