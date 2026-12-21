import { Controller } from "@hotwired/stimulus"
import { requestConfirmation } from "../lib/wa_confirmation"
import { printDocumentPaper } from "../lib/wa_document_print"

// Private single-screen composer. Paid requests originate only from an
// explicit action in this connected screen and a current server authorization.
// Never resume paid work automatically on connect/reload or retry on failure.
export default class extends Controller {
  static values = { url: String, copy: Object, locale: String, catalog: Object, providerEnabled: Boolean }
  static targets = ["status", "resume", "draftHistory", "newDraft", "createForm", "goal", "language",
    "categories", "selectionCount", "selectionDetails", "operations", "scopes", "situations", "actionDetailsPanel", "actionDetails", "createButton", "saveSelection", "cancelSelection", "selectionEditNotice", "selectionEditTitle", "selectionEditActions", "selectionCatalogNotice", "recoveryPanel", "recoveryMessage", "restoreRecovery", "discardRecovery", "retryRecovery", "recoveryStatus",
    "savedTask", "savedTitle", "savedGoal", "budgetPanel", "budgetStatus", "budgetForm",
    "budget", "revoke", "workPanel", "progress", "questions", "questionChoiceTemplate", "discover", "followup",
    "compose", "documents", "versions", "documentNotice", "clientDoc", "ownerDoc",
    "clientDownload", "ownerDownload", "editForm", "blocks", "instruction", "candidatePanel",
    "diff", "candidateClient", "candidateOwner", "discardPending", "deliveryPanel", "deliveryForm", "deliveryEmail", "deliveryCategory", "deliveryReview", "deliveryIdentity", "deliveryDocument", "deliverySend", "deliveryStatus", "deliveryReceipt"]

  connect() {
    this.connected = true
    this.unsavedAnswers = new Map()
    this.noteEditors = []
    this.guardNoteUnload = event => {
      if (!this.hasDirtyNotes() && !this.hasUnsavedAnswers()) return
      event.preventDefault()
      event.returnValue = ""
    }
    this.guardNoteVisit = event => {
      if (!this.hasDirtyNotes() && !this.hasUnsavedAnswers()) return
      event.preventDefault()
      this.statusTarget.textContent = this.t(this.hasUnsavedAnswers() ? "question_unsaved" : "private_note_leave")
    }
    window.addEventListener("beforeunload", this.guardNoteUnload)
    document.addEventListener("turbo:before-visit", this.guardNoteVisit)
    this.selectionEditing = false
    this.selectionSaveBlocked = false
    this.selectionDirty = false
    this.recoveryKnown = false
    this.recoveryCheckpoint = null
    this.recoveryAcknowledged = false
    this.recoveryFailed = false
    this.markSelectionDirty = () => {
      if (!this.selectionEditing) return
      this.selectionDirty = true
      this.recoveryAcknowledged = false
      window.addEventListener("beforeunload", this.guardSelectionUnload)
      if (!this.recoveryFailed) {
        this.recoveryStatusTarget.textContent = this.t("recovery_pending")
        this.scheduleRecovery()
      }
    }
    this.guardSelectionUnload = event => {
      if (!this.selectionEditing || !this.selectionDirty || this.recoveryAcknowledged) return
      event.preventDefault()
      event.returnValue = ""
    }
    this.guardSelectionVisit = event => {
      if (event.defaultPrevented || !this.selectionEditing || !this.selectionDirty) return
      const destination = event.detail?.url
      if (this.selectionVisitApproval && this.selectionVisitApproval === destination) {
        this.selectionVisitApproval = null
        return
      }
      event.preventDefault()
      if (!destination || this.busy || this.selectionVisitPending) return
      this.confirmSelectionVisit(destination)
    }
    this.selectionForm = this.createFormTarget
    this.selectionForm.addEventListener("input", this.markSelectionDirty)
    this.selectionForm.addEventListener("change", this.markSelectionDirty)
    document.addEventListener("turbo:before-visit", this.guardSelectionVisit)
    this.renderSelection()
    this.run(async () => {
      await this.loadList()
      const id = new URLSearchParams(location.search).get("draft_id")
      if (id && /^[1-9][0-9]*$/.test(id)) await this.loadDraft(id)
    })
  }

  disconnect() {
    this.connected = false
    window.removeEventListener("beforeunload", this.guardNoteUnload)
    document.removeEventListener("turbo:before-visit", this.guardNoteVisit)
    this.noteEditors = []
    this.syncTaskPlanLinks(null)
    clearTimeout(this.recoveryTimer)
    this.selectionForm?.removeEventListener("input", this.markSelectionDirty)
    this.selectionForm?.removeEventListener("change", this.markSelectionDirty)
    document.removeEventListener("turbo:before-visit", this.guardSelectionVisit)
    window.removeEventListener("beforeunload", this.guardSelectionUnload)
  }

  // Browser-managed reload/close still needs beforeunload until durable
  // recovery exists. Application-controlled visits use the shared White Atlas dialog.
  async confirmSelectionVisit(destination) {
    let url
    try { url = new URL(destination, location.href) } catch (_) { return }
    if (url.origin !== location.origin || !["http:", "https:"].includes(url.protocol)) return
    const dialog = document.querySelector("dialog.wa-confirm-dialog")
    const source = location.href
    const draft = this.draft
    const edit = this.selectionEditIdentity
    const current = () => this.connected && this.selectionEditing && this.selectionDirty &&
      !this.busy && this.draft === draft && this.selectionEditIdentity === edit && location.href === source
    this.selectionVisitPending = true
    try {
      const approved = await requestConfirmation(document, {
        kind: "discard",
        title: dialog?.querySelector("#wa-discard-title")?.textContent,
        message: this.t("selection_leave_warning"),
        cancel: dialog?.querySelector("[data-wa-page-dialog-target='keepEditing']")?.textContent,
        approve: dialog?.querySelector("[data-action='wa-page-dialog#confirmDiscard']")?.textContent,
        isCurrent: current
      })
      if (!approved || !current()) return
      await this.run(async () => {
        await this.stopRecoveryWrites()
        if (this.recoveryFailed) throw new Error("conflict")
        await this.removeWorkingCheckpoint()
        this.selectionVisitApproval = url.href
        window.Turbo.visit(url.href)
      })
    } finally {
      this.selectionVisitApproval = null
      this.selectionVisitPending = false
    }
  }

  t(key) { return this.copyValue[key] || key }

  async request(path = "", method = "GET", data = null) {
    const headers = { Accept: "application/json", "X-CSRF-Token": document.querySelector('meta[name="csrf-token"]')?.content || "" }
    if (method !== "GET") headers["Content-Type"] = "application/json"
    const response = await fetch(this.urlValue + path, {
      method, credentials: "same-origin", cache: "no-store", headers,
      ...(method === "GET" ? {} : { body: JSON.stringify(data || {}) })
    })
    const payload = await response.json().catch(() => null)
    if (!this.connected) throw new Error("disconnected")
    if (response.status === 204) return {}
    if (!response.ok || payload === null) {
      // Only accept the current draft returned by an authenticated action.
      if (!this.selectionEditing && payload?.draft && payload.draft.id === this.draft?.id) this.setDraft(payload.draft)
      else if (!this.selectionEditing && payload?.state && payload.id === this.draft?.id) this.setDraft(payload)
      throw new Error(response.status === 409 ? "conflict" : "error")
    }
    return payload
  }

  async run(work, allowNoteSave = false) {
    if (this.busy || !this.connected) return
    if (!allowNoteSave && this.hasDirtyNotes()) {
      this.statusTarget.textContent = this.t("private_note_leave")
      return
    }
    this.busy = true
    this.element.setAttribute("aria-busy", "true")
    const disabled = Array.from(this.element.querySelectorAll("button:not(:disabled), input:not(:disabled), textarea:not(:disabled), select:not(:disabled)"))
    disabled.forEach(node => { node.disabled = true })
    this.statusTarget.textContent = this.t("loading")
    try {
      await work()
      if (this.connected) this.statusTarget.textContent = ""
    } catch (error) {
      if (this.connected) {
        if (this.selectionEditing) {
          // Explicit save/discard can also fail before or after an autosave.
          // A formerly acknowledged checkpoint may now be stale or absent.
          clearTimeout(this.recoveryTimer)
          this.recoveryFailed = true
          this.recoveryAcknowledged = false
          this.selectionSaveBlocked = true
          if (this.selectionDirty) window.addEventListener("beforeunload", this.guardSelectionUnload)
          this.recoveryStatusTarget.textContent = this.t(error.message === "conflict" ? "recovery_conflict" : "recovery_write_error")
          this.statusTarget.textContent = this.t(error.message === "conflict" ? "selection_edit_conflict" : "selection_edit_error")
        } else this.statusTarget.textContent = this.t(["conflict", "question_unsaved", "question_conflict"].includes(error.message) ? error.message : "error")
      }
    } finally {
      disabled.forEach(node => { node.disabled = false })
      this.busy = false
      if (this.connected) {
        this.element.setAttribute("aria-busy", "false")
        this.syncQuestionControls()
        this.syncSelection()
        this.syncSelects()
        this.syncDeliveryControls()
        this.syncNoteControls()
      }
    }
  }

  path(suffix = "") {
    if (!this.draft || !Number.isSafeInteger(this.draft.id)) throw new Error("error")
    return "/" + this.draft.id + suffix
  }

  post(action, extra = {}) {
    return this.request(this.path("/" + action), "POST", { revision: this.draft.revision, ...extra })
  }

  // The title describes the work; the persisted ID identifies the draft.
  draftLabel(draft) {
    return "#" + draft.id + " · " + (draft.display_title || draft.title)
  }

  async loadList() {
    const list = await this.request()
    this.resumeTarget.replaceChildren()
    list.forEach(item => {
      const button = this.button(this.draftLabel(item), () => this.run(() => this.loadDraft(String(item.id))))
      button.classList.add("wa-inv-workspace__draft-link", "wa-record-row")
      button.dataset.draftId = String(item.id)
      const icon = this.node("span", "", "wa-record-row__icon")
      icon.append(this.glyph("file-earmark-text"))
      const title = this.node("span", this.draftLabel(item), "wa-record-row__title")
      const metadata = this.node("span", "", "wa-record-row__meta")
      metadata.append(
        this.node("span", this.t("state_" + item.state), "wa-record-row__state"),
        this.node("span", this.t("history_created") + ": " + item.created_at_label),
        this.node("span", this.t("history_updated") + ": " + item.updated_at_label)
      )
      const arrow = this.glyph("chevron-right")
      arrow.classList.add("wa-record-row__arrow")
      button.replaceChildren(icon, title, metadata, arrow)
      this.resumeTarget.append(button)
    })
    this.draftHistoryTarget.hidden = this.selectionEditing || list.length === 0
  }

  syncTaskPlanLinks(id) {
    document.querySelectorAll("[data-wa-task-plan-link]").forEach(link => {
      const visible = id && !this.selectionEditing && /^[1-9][0-9]*$/.test(String(id))
      link.hidden = !visible
      if (visible) link.href = this.urlValue + "/" + encodeURIComponent(id) + "/task_plan_page.html"
      else link.removeAttribute("href")
    })
  }

  rememberId(id) {
    this.syncTaskPlanLinks(id)
    const url = new URL(location.href)
    if (id) url.searchParams.set("draft_id", String(id))
    else url.searchParams.delete("draft_id")
    history.replaceState(history.state, "", url)
  }

  async loadDraft(id) {
    if (this.hasUnsavedAnswers() && String(this.draft.id) !== String(id)) throw new Error("question_unsaved")
    const draft = await this.request("/" + id)
    this.resetDocuments()
    this.setDraft(draft)
    this.draftHistoryTarget.open = false
    this.rememberId(draft.id)
    await this.loadSelectionRecovery()
    await this.loadDocuments()
    if (draft.refinement_status === "candidate") await this.recoverCandidate()
  }

  startNew() {
    if (this.selectionEditing) return
    if (this.hasUnsavedAnswers()) { this.statusTarget.textContent = this.t("question_unsaved"); return }
    this.run(async () => {
      this.draft = null
      this.creationKey = null
      this.resetDocuments()
      this.createFormTarget.hidden = false
      this.savedTaskTarget.hidden = true
      this.budgetPanelTarget.hidden = true
      this.workPanelTarget.hidden = true
      this.newDraftTarget.hidden = true
      this.goalTarget.value = ""
      this.languageTarget.value = this.localeValue
      this.renderSelection()
      this.rememberId(null)
      await this.loadList()
    })
  }

  // Only hydrate exact saved IDs from an unchanged catalog. Never guess a
  // missing option or silently drop an historical facet.
  canEditSelection(draft) {
    return Boolean(draft?.selection_editable && draft.selection_seed?.version === "selection_v2" &&
      draft.selection_seed.catalog_digest === this.catalogValue.digest)
  }

  restoreSelection(draft, partial = false) {
    const seed = draft.selection_seed
    this.renderSelection()
    const checkValues = (group, values) => {
      const inputs = Array.from(group.querySelectorAll("input"))
      if (!Array.isArray(values) || values.some(value => !inputs.some(input => input.value === value))) throw new Error("conflict")
      inputs.forEach(input => { input.checked = values.includes(input.value) })
    }
    for (const item of seed.items) {
      const id = item.source.id
      const category = this.catalogValue.categories.find(row => row.id === id)
      const input = this.categoryControls.get(id)
      if (!category || !input) throw new Error("conflict")
      input.checked = true
      this.toggleCategory(category)
      if (!input.checked) throw new Error("conflict")
      const facets = this.facetGroups.get(id)
      checkValues(facets.actions, item.operations)
      checkValues(facets.scopes, item.scopes)
      checkValues(facets.situation, item.situation ? [item.situation] : [])
      this.syncActionDetails(category)
      for (const [operation, detail] of Object.entries(item.action_details || {})) {
        const controls = this.actionGroups.get(id)?.actions.get(operation)?.controls
        if (!controls) throw new Error("conflict")
        for (const [key, value] of Object.entries(detail)) {
          if (!controls[key]) throw new Error("conflict")
          checkValues(controls[key], [value])
        }
      }
    }
    this.goalTarget.value = seed.notes
    this.languageTarget.value = draft.locale
    if (this.languageTarget.value !== draft.locale || !this.selectionPayload(partial)) throw new Error("conflict")
    this.actionDetailsPanelTarget.querySelector("details").open = !this.actionDetailsPanelTarget.hidden
    this.goalTarget.closest("details").open = Boolean(seed.notes)
    this.syncSelects()
  }

  setSelectionEditing(active) {
    this.selectionEditing = active
    this.syncTaskPlanLinks(active ? null : this.draft?.id)
    clearTimeout(this.recoveryTimer)
    this.selectionEditIdentity = active ? {} : null
    this.selectionDirty = false
    this.recoveryAcknowledged = false
    this.recoveryFailed = false
    this.recoveryStatusTarget.textContent = active ? this.t("recovery_idle") : ""
    window.removeEventListener("beforeunload", this.guardSelectionUnload)
    this.selectionSaveBlocked = false
    this.selectionEditTitleTarget.textContent = active && this.draft
      ? this.t("selection_edit_title") + " — " + this.draftLabel(this.draft)
      : this.t("selection_edit_title")
    this.selectionEditNoticeTarget.hidden = !active
    this.cancelSelectionTarget.hidden = !active
    this.saveSelectionTarget.hidden = !active
    this.createButtonTarget.hidden = active
    this.syncSelection()
  }

  startSelectionEdit() {
    if (this.busy || this.selectionEditing || !this.canEditSelection(this.draft) ||
        !this.recoveryKnown || this.recoveryCheckpoint) return
    this.beginSelectionEdit(this.draft)
  }

  beginSelectionEdit(source, partial = false) {
    try {
      this.restoreSelection(source, partial)
    } catch {
      this.statusTarget.textContent = this.t("selection_catalog_changed")
      return false
    }
    this.setSelectionEditing(true)
    this.createFormTarget.hidden = false
    this.savedTaskTarget.hidden = true
    this.budgetPanelTarget.hidden = true
    this.workPanelTarget.hidden = true
    this.newDraftTarget.hidden = true
    this.draftHistoryTarget.hidden = true
    this.statusTarget.textContent = ""
    this.selectionEditNoticeTarget.scrollIntoView({ block: "start" })
    return true
  }

  async loadSelectionRecovery() {
    this.recoveryKnown = false
    this.recoveryCheckpoint = null
    this.renderRecovery()
    if (this.draft?.selection_seed?.version !== "selection_v2") return
    try {
      const result = await this.request(this.path("/selection_checkpoint"))
      this.recoveryCheckpoint = result.checkpoint
      this.recoveryKnown = true
    } catch (_) {
      if (!this.connected) return
      this.recoveryKnown = false
    }
    this.renderRecovery()
  }

  renderRecovery() {
    const structured = this.draft?.selection_seed?.version === "selection_v2"
    const row = this.recoveryCheckpoint
    this.recoveryPanelTarget.hidden = !structured || (this.recoveryKnown && !row)
    this.recoveryMessageTarget.textContent = !this.recoveryKnown ? this.t("recovery_read_error") :
      this.t(row?.restorable && this.canEditSelection(this.draft) ? "recovery_available" : "recovery_stale")
    this.restoreRecoveryTarget.hidden = !this.recoveryKnown || !row?.restorable || !this.canEditSelection(this.draft)
    this.discardRecoveryTarget.hidden = !this.recoveryKnown || !row
    this.retryRecoveryTarget.hidden = this.recoveryKnown
    this.selectionEditActionsTarget.hidden = !this.canEditSelection(this.draft) || !this.recoveryKnown || Boolean(row)
  }

  retrySelectionRecovery() {
    this.run(() => this.loadSelectionRecovery())
  }

  restoreSavedRecovery() {
    if (this.busy || this.selectionEditing || !this.recoveryKnown || !this.recoveryCheckpoint?.restorable ||
        !this.canEditSelection(this.draft)) return
    const row = this.recoveryCheckpoint
    if (row.base_revision !== this.draft.revision || row.catalog_digest !== this.catalogValue.digest) return
    const seed = { ...row.selection, items: row.selection.items.map(item => ({ ...item, source: { id: item.category_id } })) }
    if (!this.beginSelectionEdit({ ...this.draft, locale: row.locale, selection_seed: seed }, true)) return
    this.selectionDirty = true
    this.recoveryAcknowledged = true
    this.recoveryStatusTarget.textContent = this.t("recovery_saved")
  }

  async discardSavedRecovery() {
    if (this.busy || this.selectionEditing || !this.recoveryKnown || !this.recoveryCheckpoint) return
    const row = this.recoveryCheckpoint
    const draft = this.draft
    const current = () => this.connected && !this.busy && !this.selectionEditing && this.draft === draft && this.recoveryCheckpoint === row
    if (!await requestConfirmation(document, {
      kind: "discard", title: this.t("recovery_discard"), message: this.t("recovery_discard_warning"),
      cancel: this.t("recovery_keep"), approve: this.t("recovery_discard"), isCurrent: current
    }) || !current()) return
    this.run(async () => {
      await this.request(this.path("/discard_selection_checkpoint"), "DELETE", { checkpoint_version: row.version })
      await this.loadDraft(String(draft.id))
    })
  }

  scheduleRecovery() {
    clearTimeout(this.recoveryTimer)
    this.recoveryTimer = setTimeout(() => this.saveRecoveryCheckpoint(), 800)
  }

  saveRecoveryCheckpoint() {
    if (!this.connected || !this.selectionEditing || this.busy || this.recoveryFailed) return
    if (this.recoveryWrite) return
    const selection = this.selectionPayload(true)
    const locale = this.languageTarget.value
    const snapshot = JSON.stringify({ selection, locale })
    const identity = this.selectionEditIdentity
    if (!selection) return
    this.recoveryWrite = (async () => {
      try {
        const result = await this.request(this.path("/save_selection_checkpoint"), "PATCH", {
          selection, locale, base_revision: this.draft.revision,
          checkpoint_version: this.recoveryCheckpoint?.version ?? null
        })
        if (!this.connected || this.selectionEditIdentity !== identity) return
        this.recoveryCheckpoint = result.checkpoint
        this.recoveryAcknowledged = JSON.stringify({ selection: this.selectionPayload(true), locale: this.languageTarget.value }) === snapshot
        this.recoveryStatusTarget.textContent = this.t(this.recoveryAcknowledged ? "recovery_saved" : "recovery_pending")
        if (this.recoveryAcknowledged) window.removeEventListener("beforeunload", this.guardSelectionUnload)
      } catch (error) {
        if (!this.connected || this.selectionEditIdentity !== identity) return
        this.recoveryFailed = true
        this.recoveryAcknowledged = false
        this.selectionSaveBlocked = true
        this.recoveryStatusTarget.textContent = this.t(error.message === "conflict" ? "recovery_conflict" : "recovery_write_error")
        this.syncSelection()
      } finally {
        this.recoveryWrite = null
        if (this.connected && this.selectionEditIdentity === identity && !this.busy && !this.recoveryFailed && !this.recoveryAcknowledged) this.scheduleRecovery()
      }
    })()
  }

  async stopRecoveryWrites() {
    clearTimeout(this.recoveryTimer)
    if (this.recoveryWrite) await this.recoveryWrite
    clearTimeout(this.recoveryTimer)
  }

  async removeWorkingCheckpoint() {
    if (!this.recoveryCheckpoint) return
    await this.request(this.path("/discard_selection_checkpoint"), "DELETE", { checkpoint_version: this.recoveryCheckpoint.version })
    this.recoveryCheckpoint = null
  }

  cancelSelectionEdit() {
    if (this.busy || !this.selectionEditing) return
    // Explicit cancel is the only in-page discard/reload path; a failed
    // reload leaves the working controls intact.
    this.run(async () => {
      await this.stopRecoveryWrites()
      // On conflict/ambiguous network failure never erase another writer's checkpoint.
      if (!this.recoveryFailed && !this.selectionSaveBlocked) await this.removeWorkingCheckpoint()
      await this.loadDraft(String(this.draft.id))
    })
  }

  create(event) {
    event.preventDefault()
    if (this.busy) return
    const fields = { locale: this.languageTarget.value, selection: this.selectionPayload() }
    if (!fields.selection) { this.statusTarget.textContent = this.t("selection_required"); return }
    if (this.selectionEditing) {
      if (this.selectionSaveBlocked) return
      this.run(async () => {
        await this.stopRecoveryWrites()
        if (this.recoveryFailed) throw new Error("conflict")
        const previousRevision = this.draft.revision
        const draft = await this.request(this.path("/update_selection"), "PATCH", {
          ...fields, revision: previousRevision, checkpoint_version: this.recoveryCheckpoint?.version ?? null
        })
        if (draft.revision !== previousRevision) this.notifyCanonicalSave()
        this.setDraft(draft)
        this.rememberId(draft.id)
        await this.loadSelectionRecovery()
        await this.loadList()
      })
      return
    }
    this.run(async () => {
      if (!this.creationKey) this.creationKey = Array.from(crypto.getRandomValues(new Uint8Array(16)), b => b.toString(16).padStart(2, "0")).join("")
      const draft = await this.request("", "POST", { ...fields, creation_key: this.creationKey })
      this.notifyCanonicalSave()
      this.creationKey = null
      this.resetDocuments()
      this.setDraft(draft)
      this.rememberId(draft.id)
      this.draftHistoryTarget.open = false
      await this.loadSelectionRecovery()
      await this.loadList()
    })
  }

  // A successful canonical response is only a read-refresh hint. The server
  // remains authoritative; creation replay cannot increment the badge locally.
  // Composer is a direct top-level route, not an embedded dialog destination.
  notifyCanonicalSave() {
    window.dispatchEvent(new Event("wa:saved-task-committed"))
  }

  syncSelects() {
    this.element.querySelectorAll("select").forEach(select =>
      select.dispatchEvent(new Event("rc-select:sync")))
  }

  choice(container, item, name, multiple = false, callback = null) {
    const label = this.node("label", "", "wa-inv-workspace__choice")
    const input = document.createElement("input")
    input.type = multiple ? "checkbox" : "radio"
    input.name = name
    input.value = item.id
    const text = this.node("span", item.label)
    if (item.mode) text.append(this.node("small", item.mode, "wa-inv-workspace__mode"))
    label.append(input)
    if (item.icon) label.append(this.glyph(item.icon, true))
    label.append(text)
    input.addEventListener("change", () => { if (callback) callback(); this.syncSelection() })
    container.append(label)
    return input
  }

  glyph(icon, tile = false) {
    const node = this.node("i", "", "bi bi-" + icon + (tile ? " wa-inv-workspace__glyph" : ""))
    node.setAttribute("aria-hidden", "true")
    return node
  }

  renderSelection() {
    this.categoriesTarget.replaceChildren()
    this.operationsTarget.replaceChildren()
    this.scopesTarget.replaceChildren()
    this.situationsTarget.replaceChildren()
    this.actionDetailsTarget.replaceChildren()
    this.actionDetailsPanelTarget.hidden = true
    this.actionDetailsPanelTarget.querySelector("details").open = false
    this.actionGroups = new Map()
    this.selectionDetailsTarget.hidden = true
    this.categoryControls = new Map()
    this.facetGroups = new Map()
    const categories = this.catalogValue.categories || []
    const max = this.catalogValue.max_categories || 6
    ;(this.catalogValue.groups || []).forEach(group => {
      const members = categories.filter(category => category.group === group.id)
      if (!members.length) return
      const fieldset = this.node("fieldset", "", "wa-inv-workspace__rubric")
      const legend = this.node("legend", "", "wa-inv-workspace__heading")
      legend.append(this.glyph(group.icon), this.node("span", group.label))
      const choices = this.node("div", "", "wa-inv-workspace__choices")
      fieldset.append(legend, choices)
      members.forEach(category => {
        const input = this.choice(choices, category, "inv-category", true, () => this.toggleCategory(category))
        this.categoryControls.set(category.id, input)
      })
      this.categoriesTarget.append(fieldset)
    })
    this.selectionCountTarget.textContent = categories.length ? this.t("category_limit").replace("%{max}", String(max)) : ""
    this.syncSelection()
  }

  facetGroup(target, category, kind) {
    const group = this.node("fieldset", "", "wa-inv-workspace__facet")
    group.dataset.categoryId = category.id
    group.dataset.facet = kind
    const legend = this.node("legend", "", "wa-inv-workspace__heading")
    legend.append(this.glyph(category.icon), this.node("span", category.label))
    const options = this.node("div", "", "wa-inv-workspace__choices")
    group.append(legend, options)
    target.append(group)
    return { group, options }
  }

  toggleCategory(category) {
    const active = this.categoryControls.get(category.id).checked
    const max = this.catalogValue.max_categories || 6
    if (active && this.selectedCategories().length > max) {
      this.categoryControls.get(category.id).checked = false
      this.statusTarget.textContent = this.t("category_limit").replace("%{max}", String(max))
      return
    }
    if (active && !this.facetGroups.has(category.id)) {
      const actions = this.facetGroup(this.operationsTarget, category, "operations")
      const scopes = this.facetGroup(this.scopesTarget, category, "scopes")
      const situation = this.facetGroup(this.situationsTarget, category, "situation")
      category.operations.forEach(item => this.choice(actions.options, item, "inv-operation-" + category.id, true, () => this.syncActionDetails(category)))
      this.catalogValue.scopes.forEach(item => this.choice(scopes.options, item, "inv-scope-" + category.id, true, () => {
        const input = scopes.options.querySelector('input[value="' + item.id + '"]')
        if (!input.checked) return
        scopes.options.querySelectorAll("input").forEach(other => {
          if (other !== input && (item.id === "unknown" || other.value === "unknown")) other.checked = false
        })
      }))
      this.catalogValue.situations.forEach(item => this.choice(situation.options, item, "inv-situation-" + category.id))
      this.facetGroups.set(category.id, { actions: actions.group, scopes: scopes.group, situation: situation.group })
    }
    const facets = this.facetGroups.get(category.id)
    if (facets) Object.values(facets).forEach(group => { group.hidden = !active; group.disabled = !active })
    this.selectionDetailsTarget.hidden = this.selectedCategories().length === 0
    this.syncActionDetails(category)
  }

  syncActionDetails(category) {
    const facets = this.facetGroups.get(category.id)
    const active = this.categoryControls.get(category.id).checked
    const selected = active && facets ? Array.from(facets.actions.querySelectorAll("input:checked"), input => input.value) : []
    let entry = this.actionGroups.get(category.id)
    if (!entry && selected.length) {
      const group = this.node("fieldset", "", "wa-inv-workspace__facet")
      group.dataset.categoryId = category.id
      const legend = this.node("legend", "", "wa-inv-workspace__heading")
      legend.append(this.glyph(category.icon), this.node("span", category.label))
      const cards = this.node("div", "", "wa-inv-workspace__action-grid")
      group.append(legend, cards)
      this.actionDetailsTarget.append(group)
      entry = { group, cards, actions: new Map() }
      this.actionGroups.set(category.id, entry)
    }
    if (entry) {
      category.operations.filter(operation => selected.includes(operation.id)).forEach(operation => {
        if (entry.actions.has(operation.id)) return
        const card = this.node("fieldset", "", "wa-inv-workspace__action-card")
        card.dataset.operationId = operation.id
        const legend = this.node("legend", "", "wa-inv-workspace__summary-title")
        legend.append(this.glyph("check2-square"), this.node("span", operation.label))
        card.append(legend)
        const controls = {}
        for (const [key, label, options] of [
          ["scope", "choose_scope", this.catalogValue.scopes],
          ["situation", "choose_situation", this.catalogValue.situations],
          ["focus", null, operation.focus_options || []]
        ]) {
          if (!options.length) continue
          const field = this.node("fieldset", "", "wa-inv-workspace__action-field")
          field.dataset.actionFacet = key
          field.append(this.node("legend", key === "focus" ? this.catalogValue.focus_label : this.t(label), "rc-field-label"))
          const choices = this.node("div", "", "wa-inv-workspace__action-options")
          const name = "inv-action-" + category.id + "-" + operation.id + "-" + key
          const unspecified = this.choice(choices, { id: "", label: this.t("action_unspecified") }, name)
          unspecified.checked = true
          options.forEach(option => this.choice(choices, option, name))
          field.append(choices)
          card.append(field)
          controls[key] = field
        }
        entry.cards.append(card)
        entry.actions.set(operation.id, { card, controls })
      })
      entry.actions.forEach(({ card }, id) => {
        card.hidden = !selected.includes(id)
        card.disabled = card.hidden
      })
      entry.group.hidden = selected.length === 0
      entry.group.disabled = entry.group.hidden
    }
    this.actionDetailsPanelTarget.hidden = !Array.from(this.actionGroups.values()).some(group => !group.group.hidden)
  }

  selectedCategories() {
    return Array.from(this.categoryControls || []).filter(([, input]) => input.checked).map(([id]) => id)
  }

  selectionPayload(partial = false) {
    const ids = this.selectedCategories()
    if ((!partial && !ids.length) || ids.length > (this.catalogValue.max_categories || 6)) return null
    const items = []
    for (const id of ids) {
      const facets = this.facetGroups.get(id)
      if (!facets) return null
      const operations = Array.from(facets.actions.querySelectorAll("input:checked"), input => input.value)
      const scopes = Array.from(facets.scopes.querySelectorAll("input:checked"), input => input.value)
      const situation = facets.situation.querySelector("input:checked")?.value ?? null
      if (!partial && (!operations.length || !scopes.length || !situation)) return null
      const item = { category_id: id, operations, scopes, situation }
      const details = {}
      for (const operation of operations) {
        const controls = this.actionGroups.get(id)?.actions.get(operation)?.controls
        if (!controls) continue
        const detail = {}
        for (const key of ["scope", "situation", "focus"]) {
          const value = controls[key]?.querySelector("input:checked")?.value
          if (value) detail[key] = value
        }
        if (Object.keys(detail).length) details[operation] = detail
      }
      if (Object.keys(details).length) item.action_details = details
      items.push(item)
    }
    return { catalog_digest: this.catalogValue.digest, items, notes: partial ? this.goalTarget.value : this.goalTarget.value.trim() }
  }

  syncSelection() {
    const valid = Boolean(this.selectionPayload())
    this.createButtonTarget.disabled = this.busy || this.selectionEditing || !valid
    this.saveSelectionTarget.disabled = this.busy || !this.selectionEditing || this.selectionSaveBlocked || !valid
  }

  money(ticks) { return "$" + (Number(ticks || 0) / 10000000000).toFixed(2) }

  pending() {
    return this.draft.state === "generating" || this.draft.composition_status === "pending" ||
      ["pending", "candidate"].includes(this.draft.refinement_status)
  }

  setDraft(draft) {
    this.clearDelivery()
    this.draft = draft
    this.setSelectionEditing(false)
    this.recoveryKnown = false
    this.recoveryCheckpoint = null
    this.draftHistoryTarget.hidden = this.resumeTarget.children.length === 0
    this.renderRecovery()
    this.selectionCatalogNoticeTarget.hidden = !(draft.selection_editable && !this.canEditSelection(draft))
    this.createFormTarget.hidden = true
    this.newDraftTarget.hidden = false
    this.savedTaskTarget.hidden = false
    this.savedTitleTarget.textContent = this.draftLabel(draft)
    this.renderSavedGoal(draft)
    this.budgetPanelTarget.hidden = false
    this.workPanelTarget.hidden = false
    this.workPanelTarget.classList.toggle("wa-inv-workspace__work-empty", draft.questions.length === 0 && !this.pending() && !this.providerEnabledValue)
    const budget = draft.ai_budget
    this.renderBudget(budget)
    this.budgetFormTarget.hidden = this.pending() || !this.providerEnabledValue
    if (budget.limit_ticks) this.budgetTarget.value = String(Math.round(budget.limit_ticks / 100000000))
    this.syncSelects()
    this.revokeTarget.hidden = !budget.authorized || this.pending()
    let progress = this.t("state_" + draft.state) + " · " + draft.questions.filter(card => Object.hasOwn(draft.answers, card.id)).length + "/" + draft.questions.length
    if (this.pending()) progress += " · " + this.t("pending")
    if ([draft.composition_status, draft.refinement_status].includes("budget_blocked")) progress += " · " + this.t("budget_blocked")
    this.progressTarget.textContent = progress
    this.discoverTarget.hidden = !this.providerEnabledValue || draft.state !== "draft" || !budget.authorized || this.pending()
    this.followupTarget.hidden = !this.providerEnabledValue || draft.state !== "ready" || draft.discovery_round !== 1 || !draft.questions.length || !budget.authorized || this.pending()
    this.composeTarget.hidden = !this.providerEnabledValue || draft.state !== "ready" || !budget.authorized || this.pending()
    this.renderQuestions()
    this.updateEditVisibility()
  }

  // A presentation-only projection of the persisted selection. Never infer
  // a historical choice from a changed profile or parse free text as facts.
  renderSavedGoal(draft) {
    const target = this.savedGoalTarget
    target.replaceChildren()
    const seed = draft.selection_seed
    const catalog = this.catalogValue
    const fallback = () => {
      target.replaceChildren(this.node("p", draft.goal, "wa-inv-workspace__summary-notes"))
      this.appendSavedActionDetails(target, draft.action_detail_projection)
    }
    if (seed?.version !== "selection_v2" || !Array.isArray(seed.items) ||
        !seed.items.length || seed.catalog_digest !== catalog.digest) return fallback()

    const categories = new Map((catalog.categories || []).map(item => [item.id, item]))
    const scopeLabels = new Map((catalog.scopes || []).map(item => [item.id, item.label]))
    const situationLabels = new Map((catalog.situations || []).map(item => [item.id, item.label]))
    const grid = this.node("div", "", "wa-inv-workspace__summary-grid")
    const rows = []
    for (const item of seed.items) {
      const category = categories.get(item.source?.id)
      if (!category || !Array.isArray(item.operations) || !Array.isArray(item.scopes)) return fallback()
      const operations = new Map(category.operations.map(entry => [entry.id, entry.label]))
      const actions = item.operations.map(id => operations.get(id))
      const volumes = item.scopes.map(id => scopeLabels.get(id))
      const situation = situationLabels.get(item.situation)
      if (!actions.length || !volumes.length || actions.some(label => !label) ||
          volumes.some(label => !label) || !situation) return fallback()

      rows.push({ category, actions, volumes, situation, operationIds: item.operations })
      const card = this.node("article", "", "wa-inv-workspace__summary-card")
      const heading = this.node("h3", "", "wa-inv-workspace__summary-title")
      const icon = this.glyph(category.icon)
      icon.classList.add("wa-inv-workspace__summary-icon")
      heading.append(icon, this.node("span", category.label))
      const facts = this.node("dl", "", "wa-inv-workspace__summary-facts")
      for (const [label, value] of [
        [this.t("choose_operations"), actions.join(", ")],
        [this.t("choose_scope"), volumes.join(", ")],
        [this.t("choose_situation"), situation]
      ]) {
        const row = this.node("div")
        row.append(this.node("dt", label), this.node("dd", value))
        facts.append(row)
      }
      card.append(heading, facts)
      grid.append(card)
    }
    target.append(grid, this.renderWorkSummary(rows))
    this.appendSavedActionDetails(target, draft.action_detail_projection, true)
    if (seed.notes) {
      const notes = this.node("section", "", "wa-inv-workspace__summary-card")
      const heading = this.node("h3", "", "wa-inv-workspace__summary-title")
      const icon = this.glyph("pencil-square")
      icon.classList.add("wa-inv-workspace__summary-icon")
      heading.append(icon, this.node("span", this.t("optional_notes")))
      notes.append(heading, this.node("p", seed.notes, "wa-inv-workspace__summary-notes"))
      target.append(notes)
    }
  }

  appendSavedActionDetails(target, groups, matrix = false) {
    if (!Array.isArray(groups) || !groups.length) return
    const section = this.node("section", "", "wa-inv-workspace__summary-card wa-inv-workspace__saved-action-details")
    const heading = this.node("h3", "", "wa-inv-workspace__summary-title")
    const icon = this.glyph("sliders")
    icon.classList.add("wa-inv-workspace__summary-icon")
    heading.append(icon, this.node("span", this.t("saved_action_details")))
    section.append(heading)
    if (matrix) section.append(this.node("p", this.t("action_details_summary_hint"), "rc-hint"))
    groups.forEach(group => {
      const title = this.node("h4", "", "wa-inv-workspace__summary-title")
      title.append(this.glyph(group.icon), this.node("span", group.category))
      const cards = this.node("div", "", "wa-inv-workspace__action-grid")
      group.actions.forEach(action => {
        const card = this.node("article", "", "wa-inv-workspace__saved-action")
        card.append(this.node("h5", action.operation, "wa-inv-workspace__summary-title"))
        const facts = this.node("dl", "", "wa-inv-workspace__summary-facts")
        for (const [key, value] of [["choose_scope", action.scope], ["choose_situation", action.situation]]) {
          const row = this.node("div")
          row.append(this.node("dt", this.t(key)), this.node("dd", value ?? this.t("action_unspecified")))
          facts.append(row)
        }
        if (action.focus != null) {
          const row = this.node("div")
          row.append(this.node("dt", this.catalogValue.focus_label), this.node("dd", action.focus))
          facts.append(row)
        }
        card.append(facts)
        cards.append(card)
      })
      const block = this.node("div", "", "wa-inv-workspace__saved-action-group")
      block.append(title, cards)
      section.append(block)
    })
    target.append(section)
  }

  renderWorkSummary(rows) {
    const section = this.node("section", "", "wa-inv-workspace__summary-card wa-inv-workspace__work-summary")
    const heading = this.node("h3", "", "wa-inv-workspace__summary-title")
    const icon = this.glyph("bar-chart")
    icon.classList.add("wa-inv-workspace__summary-icon")
    heading.append(icon, this.node("span", this.t("summary_total")))
    const labels = ["summary_direction", "choose_operations", "choose_scope", "choose_situation"].map(key => this.t(key))
    const wrap = this.node("div", "", "wa-inv-workspace__table-wrap")
    const table = this.node("table", "", "wa-inv-workspace__work-table")
    table.setAttribute("aria-label", this.t("summary_total"))
    const thead = this.node("thead")
    const headRow = this.node("tr")
    labels.forEach(label => {
      const th = this.node("th", label)
      th.scope = "col"
      headRow.append(th)
    })
    thead.append(headRow)
    const tbody = this.node("tbody")
    rows.forEach(row => {
      const tr = this.node("tr")
      const th = this.node("th")
      th.scope = "row"
      const title = this.node("span", "", "wa-inv-workspace__table-direction")
      title.append(this.glyph(row.category.icon), this.node("span", row.category.label))
      th.append(title)
      tr.append(th)
      ;[row.actions.join(", "), row.volumes.join(", "), row.situation].forEach((value, index) => {
        const cell = this.node("td")
        const label = this.node("span", labels[index + 1], "wa-inv-workspace__mobile-label")
        label.setAttribute("aria-hidden", "true")
        cell.append(label, this.node("span", value))
        tr.append(cell)
      })
      tbody.append(tr)
    })
    table.append(thead, tbody)
    wrap.append(table)

    const metrics = this.node("div", "", "wa-inv-workspace__work-metrics")
    const operations = rows.flatMap(row => row.operationIds)
    for (const [iconName, key, value] of [
      ["layers", "summary_directions", rows.length],
      ["check2-square", "summary_actions", operations.length],
      ["list-check", "summary_action_types", new Set(operations).size]
    ]) {
      const metric = this.node("div", "", "wa-inv-workspace__metric")
      const caption = this.node("span", "", "wa-inv-workspace__metric-label wa-inv-workspace__icon-label")
      caption.append(this.glyph(iconName), this.node("span", this.t(key)))
      metric.append(caption, this.node("strong", String(value), "wa-inv-workspace__metric-value"))
      metrics.append(metric)
    }

    const breakdown = this.node("div", "", "wa-inv-workspace__work-breakdown")
    for (const [key, values] of [
      ["summary_operations", rows.flatMap(row => row.actions)],
      ["summary_scopes", rows.flatMap(row => row.volumes)],
      ["summary_situations", rows.map(row => row.situation)]
    ]) {
      const counts = new Map()
      values.forEach(value => counts.set(value, (counts.get(value) || 0) + 1))
      const group = this.node("div", "", "wa-inv-workspace__breakdown-card")
      group.append(this.node("h4", this.t(key)))
      const list = this.node("dl")
      counts.forEach((count, label) => {
        const fact = this.node("div")
        fact.append(this.node("dt", label), this.node("dd", String(count)))
        list.append(fact)
      })
      group.append(list)
      breakdown.append(group)
    }
    section.append(heading, wrap, metrics, breakdown,
      this.node("p", this.t("summary_count_note"), "rc-hint mb-0"))
    return section
  }

  renderBudget(budget) {
    const target = this.budgetStatusTarget
    target.replaceChildren()
    for (const [iconName, label, value] of [
      ["shield-check", this.t("ai_title"), this.t(budget.authorized ? "authorized" : "not_authorized")],
      ["receipt", this.t("billed"), this.money(budget.billed_ticks)],
      ["clock", this.t("held"), this.money(budget.held_ticks)],
      ["wallet2", this.t("remaining"), this.money(budget.remaining_ticks)]
    ]) {
      const metric = this.node("div", "", "wa-inv-workspace__metric")
      const caption = this.node("span", "", "wa-inv-workspace__metric-label wa-inv-workspace__icon-label")
      caption.append(this.glyph(iconName), this.node("span", label))
      metric.append(caption, this.node("strong", value, "wa-inv-workspace__metric-value"))
      target.append(metric)
    }
  }

  async authorize(event) {
    event.preventDefault()
    const limit = Number(this.budgetTarget.value)
    const draft = this.draft
    const source = location.href
    const current = () => this.connected && !this.busy && this.providerEnabledValue &&
      this.draft === draft && Boolean(draft) && !this.pending() && location.href === source &&
      Number(this.budgetTarget.value) === limit && [10,20,30,40,50].includes(limit)
    if (!current()) return
    const approved = await requestConfirmation(document, {
      kind: "paid", title: this.t("ai_title"),
      message: this.t("budget") + ": $" + (limit / 100).toFixed(2) + ". " + this.t("consent"),
      cancel: this.t("delivery_cancel"), approve: this.t("approve"), isCurrent: current
    })
    if (!approved || !current()) return
    this.run(async () => {
      this.setDraft(await this.post("authorize_ai", { limit_cents: limit, paid_consent: true }))
      if (this.draft.state === "draft") await this.generateQuestions("discover")
    })
  }

  revoke() {
    this.run(async () => this.setDraft(await this.post("revoke_ai")))
  }

  discover() { this.run(() => this.generateQuestions("discover")) }
  followup() { this.run(() => { if (this.hasUnsavedAnswers()) throw new Error("question_unsaved"); return this.generateQuestions("followup") }) }
  compose() { this.run(() => this.generateDocuments()) }

  async generateQuestions(action) {
    const updated = await this.post(action)
    this.activeQuestionId = updated.questions.find(card => !Object.hasOwn(updated.answers, card.id))?.id || this.activeQuestionId
    this.setDraft(updated)
  }

  async generateDocuments() {
    if (this.hasUnsavedAnswers()) throw new Error("question_unsaved")
    const result = await this.post("compose")
    this.setDraft(result.draft)
    await this.loadDocuments()
  }

  node(tag, text = "", cls = "") {
    const node = document.createElement(tag)
    node.textContent = text
    if (cls) node.className = cls
    return node
  }

  button(label, action, primary = false) {
    const button = this.node("button", label, "rc-action " + (primary ? "rc-action--primary" : "rc-action--quiet"))
    button.type = "button"
    button.addEventListener("click", action)
    return button
  }

  questionAction(label, icon, action, primary = false) {
    const button = this.button("", action, primary)
    button.append(this.glyph(icon), this.node("span", label, "rc-action-label"))
    return button
  }

  openQuestion(id) {
    if (this.busy || this.pending() || !this.draft.questions.some(card => card.id === id)) return
    if (this.hasUnsavedAnswers()) { this.statusTarget.textContent = this.t("question_unsaved"); return }
    this.activeQuestionId = id
    this.renderQuestions()
    this.questionsTarget.querySelector("legend")?.focus()
  }

  renderQuestions() {
    this.questionsTarget.replaceChildren()
    const cards = this.draft.questions
    if (!cards.length) return
    const saved = id => Object.hasOwn(this.draft.answers, id)
    if (this.questionDraftId !== this.draft.id || !cards.some(card => card.id === this.activeQuestionId)) {
      this.questionDraftId = this.draft.id
      this.activeQuestionId = (cards.find(card => !saved(card.id)) || cards[0]).id
    }
    const index = cards.findIndex(card => card.id === this.activeQuestionId)
    const card = cards[index]
    const count = cards.filter(item => saved(item.id)).length
    const track = this.node("div", "", "ws-owner-progress-track d-flex")
    track.setAttribute("role", "progressbar")
    track.setAttribute("aria-label", this.t("questions"))
    track.setAttribute("aria-valuemin", "0")
    track.setAttribute("aria-valuemax", String(cards.length))
    track.setAttribute("aria-valuenow", String(count))
    cards.forEach(item => track.append(this.node("span", "", "ws-owner-progress-segment flex-fill" + (saved(item.id) ? " is-complete" : ""))))
    const nav = this.node("nav", "", "wa-action-rail mt-3")
    nav.setAttribute("aria-label", this.t("review_questions"))
    const previous = this.questionAction(this.t("previous_question"), "chevron-left", () => this.openQuestion(cards[index - 1]?.id))
    const next = this.questionAction(this.t("next_question"), "chevron-right", () => this.openQuestion(cards[index + 1]?.id))
    previous.dataset.questionNav = index === 0 ? "boundary" : "enabled"
    next.dataset.questionNav = index === cards.length - 1 ? "boundary" : "enabled"
    nav.append(previous, this.node("span", String(index + 1) + "/" + cards.length, "ws-owner-tag"), next)
    this.questionsTarget.append(track, nav)

    const fieldset = this.node("fieldset", "", "wa-inv-workspace__question")
    fieldset.dataset.controller = "wa-choice-group"
    fieldset.dataset.action = "change->wa-choice-group#changed"
    const legend = this.node("legend", card.text)
    legend.tabIndex = -1
    fieldset.append(legend)
    const key = this.draft.id + ":" + card.id
    const persisted = this.draft.answers[card.id] || { selected: [], custom: "", unknown: false }
    const equal = (a, b) => a.unknown === b.unknown && a.custom === b.custom &&
      a.selected.length === b.selected.length && a.selected.every(value => b.selected.includes(value))
    const dirty = this.unsavedAnswers.get(key)
    // A lost response may already have committed the exact answer. A free
    // refresh can acknowledge that result, but must never rebase other edits.
    if (dirty && equal(dirty.answer, persisted)) this.unsavedAnswers.delete(key)
    const working = this.unsavedAnswers.get(key)
    const existing = working?.answer || persisted
    const baseRevision = working?.revision ?? this.draft.revision
    const conflictNotice = this.node("p", this.t("question_conflict"), "rc-notice")
    conflictNotice.setAttribute("role", "status")
    conflictNotice.hidden = !working || baseRevision === this.draft.revision
    fieldset.append(conflictNotice)
    const rows = this.node("div", "", "d-grid gap-2")
    const inputs = card.options.map((option, offset) => {
      const row = this.questionChoiceTemplateTarget.content.firstElementChild.cloneNode(true)
      const input = row.querySelector("input")
      input.type = card.multiple ? "checkbox" : "radio"
      input.name = "inv-answer-" + card.id
      input.id = "inv-answer-" + index + "-" + offset
      input.value = option
      input.checked = existing.selected.includes(option)
      row.querySelector(".wa-choice-toggle__label").textContent = option
      rows.append(row)
      return input
    })
    fieldset.append(rows)
    let unknownMode = existing.unknown
    const custom = document.createElement("textarea")
    custom.className = "rc-input wa-inv-workspace__compact-input"
    custom.rows = 1
    custom.maxLength = 600
    custom.value = existing.custom
    custom.dataset.controller = "wa-autogrow"
    custom.dataset.waAutogrowSmoothValue = "true"
    custom.dataset.action = "input->wa-autogrow#resize"
    const customLabel = this.node("label", this.t("custom"), "rc-field-label")
    const noteRow = this.node("span", "", "wa-inv-workspace__note-row")
    noteRow.append(this.glyph("chat-left-text"), custom)
    customLabel.append(noteRow)
    const disclosure = this.node("div", "", "wa-choice-toggle__assessment wa-inv-workspace__custom-disclosure")
    disclosure.id = "inv-question-custom"
    const inner = this.node("div", "", "wa-choice-toggle__assessment-inner")
    inner.append(customLabel)
    disclosure.append(inner)
    const customButton = this.questionAction(this.t("custom"), "pencil-square", () => {
      showCustom(disclosure.inert)
      if (!disclosure.inert) custom.focus()
    })
    customButton.dataset.invQuestionCustom = "true"
    customButton.setAttribute("aria-controls", disclosure.id)
    const showCustom = open => {
      customButton.setAttribute("aria-expanded", String(open))
      disclosure.inert = !open
    }
    showCustom(Boolean(existing.custom))
    const unknown = this.questionAction(this.t("unknown"), "question-circle", () => {
      unknownMode = !unknownMode
      if (unknownMode) {
        inputs.forEach(input => { input.checked = false })
        custom.value = ""
        custom.dispatchEvent(new Event("input", { bubbles: true }))
        showCustom(false)
        inputs[0]?.dispatchEvent(new Event("change", { bubbles: true }))
      }
      remember()
    })
    unknown.classList.add("wa-choice-special")
    customButton.classList.add("wa-choice-special")
    const special = this.node("div", "", "wa-action-rail wa-choice-special-rail mt-3")
    if (card.multiple) {
      const bulk = this.questionAction(this.t("select_all"), "check2-square", () => {})
      bulk.classList.add("wa-choice-special")
      bulk.dataset.waChoiceGroupTarget = "bulk"
      bulk.dataset.action = "wa-choice-group#bulk"
      bulk.dataset.selectLabel = this.t("select_all")
      bulk.dataset.clearLabel = this.t("clear_all")
      special.append(bulk)
    }
    special.append(customButton, unknown)
    fieldset.append(special, disclosure)
    const answer = () => ({ selected: inputs.filter(input => input.checked).map(input => input.value), custom: custom.value.trim(), unknown: unknownMode })
    const discard = this.questionAction(this.t("discard_answer"), "arrow-counterclockwise", () => {
      this.unsavedAnswers.delete(key)
      this.statusTarget.textContent = ""
      this.renderQuestions()
      this.updateEditVisibility()
      this.questionsTarget.querySelector("legend")?.focus()
    })
    const remember = () => {
      if (equal(answer(), persisted)) this.unsavedAnswers.delete(key)
      else this.unsavedAnswers.set(key, { answer: answer(), revision: this.unsavedAnswers.get(key)?.revision ?? this.draft.revision })
      conflictNotice.hidden = !this.unsavedAnswers.has(key) || this.unsavedAnswers.get(key).revision === this.draft.revision
      unknown.setAttribute("aria-pressed", String(unknownMode))
      discard.hidden = !this.unsavedAnswers.has(key)
      this.updateEditVisibility()
    }
    custom.addEventListener("input", () => { if (custom.value.trim()) unknownMode = false; remember() })
    inputs.forEach(input => input.addEventListener("change", () => {
      if (inputs.some(item => item.checked)) unknownMode = false
      remember()
    }))
    unknown.setAttribute("aria-pressed", String(unknownMode))
    discard.hidden = !this.unsavedAnswers.has(key)
    const save = this.questionAction(this.t("save_answer"), "check2", () => {
      const value = answer()
      if (!value.unknown && !value.selected.length && !value.custom) {
        this.statusTarget.textContent = this.t("answer_required")
        return
      }
      if (!saved(card.id) || !equal(value, persisted)) this.saveAnswer(card.id, value, this.unsavedAnswers.get(key)?.revision ?? this.draft.revision)
    }, true)
    const actions = this.node("div", "", "wa-action-rail mt-3")
    actions.append(discard, save)
    fieldset.append(actions)
    this.questionsTarget.append(fieldset)

    const review = this.node("details", "", "ws-owner-details mt-3")
    review.dataset.controller = "wa-accordion"
    const summary = this.node("summary")
    summary.dataset.action = "click->wa-accordion#toggle"
    summary.append(this.glyph("clipboard-check"), this.node("span", this.t("review_questions")))
    const list = this.node("div", "", "d-grid gap-2 mt-2")
    list.dataset.waAccordionTarget = "content"
    cards.forEach(item => {
      const row = this.button("", () => this.openQuestion(item.id))
      row.className = "wa-record-row"
      const result = this.draft.answers[item.id]
      const icon = this.node("span", "", "wa-record-row__icon")
      icon.append(this.glyph(result ? (result.unknown ? "question-circle" : "check2") : "circle"))
      const title = this.node("span", item.text, "wa-record-row__title")
      if (result) {
        const label = result.unknown ? this.t("unknown") : [...result.selected, result.custom].filter(Boolean).join(" · ")
        title.append(this.node("small", label, "d-block text-break wa-choice-saved-note"))
      }
      const arrow = this.glyph("chevron-right")
      arrow.classList.add("wa-record-row__arrow")
      row.append(icon, title, arrow)
      row.dataset.questionNav = "enabled"
      if (item.id === card.id) row.setAttribute("aria-current", "step")
      list.append(row)
    })
    review.append(summary, list)
    this.questionsTarget.append(review)
    this.syncQuestionControls()
  }

  syncQuestionControls() {
    if (!this.draft) return
    const disabled = this.busy || !["questions", "ready"].includes(this.draft.state) || this.pending()
    this.questionsTarget.querySelectorAll("fieldset").forEach(fieldset => { fieldset.disabled = disabled })
    this.questionsTarget.querySelectorAll("[data-question-nav]").forEach(button => {
      button.disabled = disabled || button.dataset.questionNav === "boundary"
    })
  }

  hasUnsavedAnswers() {
    return this.draft && this.draft.questions.some(card => this.unsavedAnswers.has(this.draft.id + ":" + card.id))
  }

  saveAnswer(id, answer, revision) {
    this.run(async () => {
      if (revision !== this.draft.revision) throw new Error("question_conflict")
      let updated
      try {
        updated = await this.request(this.path("/answer"), "PATCH", { revision, question_id: id, answer })
      } catch (error) {
        if (error.message === "conflict") throw new Error("question_conflict")
        throw error
      }
      this.unsavedAnswers.delete(this.draft.id + ":" + id)
      const index = updated.questions.findIndex(card => card.id === id)
      const next = [...updated.questions.slice(index + 1), ...updated.questions.slice(0, index)]
        .find(card => !Object.hasOwn(updated.answers, card.id))
      this.activeQuestionId = next?.id || id
      this.setDraft(updated)
      await this.loadDocuments()
      this.questionsTarget.querySelector("legend")?.focus()
    })
  }

  resetDocuments() {
    this.noteEditors = []
    this.clearDelivery()
    this.deliveryPanelTarget.hidden = true
    this.deliveryEmailTarget.value = ""
    this.deliveryCategoryTarget.value = ""
    this.currentDocument = null
    this.candidate = null
    this.latest = null
    this.documentsTarget.hidden = true
    this.candidatePanelTarget.hidden = true
    this.editFormTarget.hidden = true
    this.element.querySelectorAll(".wa-inv-workspace__perspectives input[value=owner]").forEach(input => { input.checked = true })
    this.clientDocTarget.textContent = ""
    this.ownerDocTarget.textContent = ""
    this.candidateClientTarget.textContent = ""
    this.candidateOwnerTarget.textContent = ""
    this.diffTarget.replaceChildren()
    this.blocksTarget.replaceChildren()
    this.instructionTarget.value = ""
    this.clientDownloadTarget.removeAttribute("href")
    this.ownerDownloadTarget.removeAttribute("href")
  }

  async loadDocuments() {
    const result = await this.request(this.path("/revisions"))
    this.latest = result.revisions[0] || null
    this.sourceDigest = result.current_source_digest
    this.versionsTarget.replaceChildren()
    result.revisions.forEach(row => this.versionsTarget.add(new Option(this.t("version_prefix") + " " + row.number, row.number)))
    if (this.latest) {
      this.versionsTarget.value = String(this.latest.number)
      this.syncSelects()
      await this.loadPreview(this.latest.number)
    } else {
      this.documentsTarget.hidden = true
      this.currentDocument = null
    }
  }

  selectVersion(event) {
    const number = Number(event.target.value)
    if (this.hasDirtyNotes()) {
      event.target.value = String(this.currentDocument.revision.number)
      this.syncSelects()
      this.statusTarget.textContent = this.t("private_note_leave")
      return
    }
    this.run(() => this.loadPreview(number))
  }

  // Render only canonical, server-projected fields as text nodes.
  // The exact original bytes (including the full digest) remain accessible.
  documentDisclosure(label, icon, content, extraClass = "") {
    const details = this.node("details", "", "wa-inv-workspace__info " + extraClass)
    details.dataset.controller = "wa-accordion"
    const summary = this.node("summary")
    summary.dataset.action = "click->wa-accordion#toggle"
    summary.append(this.glyph(icon), this.node("span", label))
    const body = this.node("div", "", "wa-inv-workspace__disclosure-body")
    body.setAttribute("data-wa-accordion-target", "content")
    body.append(content)
    details.append(summary, body)
    return details
  }

  documentField(value, mentions = [], parts = []) {
    const group = this.node("div", "", "wa-inv-workspace__document-field")
    if (Array.isArray(mentions) && mentions.length) {
      const tech = this.node("div", "", "wa-inv-workspace__technology")
      tech.append(this.node("span", this.t("technologies_mentioned"), "wa-inv-workspace__technology-label"))
      const list = this.node("div", "", "ws-owner-skill-list")
      for (const name of mentions) {
        const chip = this.node("span", "", "ws-owner-skill-chip")
        chip.append(this.glyph("code-slash"), this.node("span", name))
        list.append(chip)
      }
      tech.append(list)
      group.append(tech)
    }
    const outline = this.node("div", "", "wa-inv-workspace__outline")
    for (const part of parts.length ? parts : [{ kind: "paragraph", text: value }]) {
      if (part.kind === "list") {
        if (part.label) outline.append(this.node("h6", part.label, "wa-inv-workspace__outline-label"))
        const list = this.node("ul", "", "wa-prose wa-inv-workspace__outline-list")
        for (const item of part.items) list.append(this.node("li", item))
        outline.append(list)
      } else {
        outline.append(this.node(part.kind === "heading" ? "h6" : "p", part.text,
          part.kind === "heading" ? "wa-inv-workspace__outline-label" : "wa-prose"))
      }
    }
    group.append(outline)
    return group
  }

  // A printable-style semantic projection, not a new canonical document.
  // All headings and content are text nodes; the exact original remains a file.
  documentPaper(raw, presentation, audience) {
    const paper = this.node("article", "", "wa-inv-workspace__paper")
    paper.append(this.node("h4", presentation.title, "wa-inv-workspace__document-title"),
      this.node("p", presentation.revision_label + ": " + presentation.digest, "wa-inv-workspace__paper-digest"))
    for (const block of presentation.blocks) {
      const section = this.node("section", "", "wa-inv-workspace__paper-section")
      const title = this.node("h5", "", "wa-inv-workspace__paper-heading")
      title.append(this.glyph(block.section_icon || "file-earmark-text"), this.node("span", block.id + " · " + block.section_label))
      section.append(title, this.node("span", block.status_label, "wa-inv-workspace__requirement-state"))
      const fields = audience === "owner" ? ["technical", "human"] : ["human", "technical"]
      for (const field of fields) {
        const label = field === "human" ? presentation.human_label : presentation.technical_label
        section.append(this.node("h6", label, "wa-inv-workspace__outline-label"),
          this.documentField(block[field], [], block[field + "_parts"] || []))
      }
      if (Array.isArray(block.decision_options) && block.decision_options.length) {
        section.append(this.node("h6", block.decision_label, "wa-inv-workspace__outline-label"))
        if (block.decision_hint) section.append(this.node("p", block.decision_hint, "rc-hint"))
        const list = this.node("ul", "", "wa-prose wa-inv-workspace__outline-list")
        for (const option of block.decision_options) list.append(this.node("li", option))
        section.append(list)
      }
      paper.append(section)
    }
    const download = this.button(this.t("download"), () => {
      const url = URL.createObjectURL(new Blob([raw], { type: "text/plain;charset=utf-8" }))
      const link = document.createElement("a")
      link.href = url
      link.download = "invitation-" + audience + "-" + presentation.digest.slice(0, 12) + ".md"
      document.body.append(link)
      link.click()
      link.remove()
      window.setTimeout(() => URL.revokeObjectURL(url), 1000)
    })
    download.prepend(this.glyph("download"))
    const actions = this.node("div", "", "wa-inv-workspace__actions")
    const pdf = this.button("PDF", () => printDocumentPaper(paper))
    pdf.prepend(this.glyph("file-earmark-pdf"))
    actions.append(download, pdf)
    paper.append(actions)
    return paper
  }

  hasDirtyNotes() {
    return (this.noteEditors || []).some(editor => editor.input.value !== editor.saved)
  }

  syncNoteControls() {
    for (const editor of this.noteEditors || []) {
      const dirty = editor.input.value !== editor.saved
      editor.save.disabled = this.busy || !editor.editable || !dirty
      editor.discard.disabled = this.busy || !editor.editable || !dirty
      editor.status.textContent = editor.error || this.t(!editor.editable ? "private_note_read_only" :
        dirty ? "private_note_unsaved" : editor.version > 0 ? "private_note_saved" : "private_note_empty")
      editor.status.dataset.noteState = editor.error ? "error" : dirty ? "dirty" : editor.version > 0 ? "saved" : "empty"
    }
  }

  attachPrivateNotes(result, projection) {
    this.noteEditors = []
    if (!projection || projection.document_number !== result.revision.number ||
        projection.package_digest !== result.revision.package_digest || !projection.notes ||
        typeof projection.editable !== "boolean") {
      const message = this.node("p", this.t("private_note_unavailable"), "rc-notice rc-notice--error")
      message.setAttribute("role", "status")
      this.ownerDocTarget.append(message)
      return
    }
    for (const card of this.ownerDocTarget.querySelectorAll(".wa-inv-workspace__requirement[data-requirement-id]")) {
      const id = card.dataset.requirementId
      const prior = projection.notes[id] || { note: "", version: 0 }
      const box = this.node("div", "", "wa-inv-workspace__private-note")
      const label = this.node("label", this.t("private_note_label"), "rc-field-label")
      const input = document.createElement("textarea")
      input.id = "inv-private-note-" + result.revision.number + "-" + id
      input.className = "rc-input wa-inv-workspace__compact-input"
      input.rows = 1
      input.maxLength = 200
      input.placeholder = this.t("private_note_placeholder")
      input.value = prior.note
      input.readOnly = !projection.editable
      input.dataset.controller = "wa-autogrow"
      input.dataset.waAutogrowSmoothValue = "true"
      input.dataset.action = "input->wa-autogrow#resize"
      label.htmlFor = input.id
      const row = this.node("div", "", "wa-inv-workspace__note-row")
      row.append(this.glyph("chat-left-text"), input)
      const status = this.node("span", "", "rc-hint wa-inv-workspace__note-status")
      status.id = input.id + "-status"
      status.setAttribute("role", "status")
      input.setAttribute("aria-describedby", status.id)
      const editor = { id, input, status, saved: prior.note, version: prior.version,
        editable: projection.editable, error: "", revision: result.revision }
      editor.save = this.button(this.t("private_note_save"), () => this.savePrivateNote(editor), true)
      editor.save.prepend(this.glyph("check2"))
      editor.discard = this.button(this.t("private_note_discard"), () => {
        input.value = editor.saved
        editor.error = ""
        input.dispatchEvent(new Event("input", { bubbles: true }))
      })
      editor.discard.prepend(this.glyph("arrow-counterclockwise"))
      const actions = this.node("div", "", "wa-inv-workspace__note-actions")
      if (projection.editable) actions.append(editor.save, editor.discard)
      else status.textContent = this.t("private_note_read_only")
      actions.append(status)
      input.addEventListener("input", () => {
        editor.error = ""
        this.syncNoteControls()
        this.syncDeliveryControls()
      })
      box.append(label, row, actions)
      card.append(box)
      this.noteEditors.push(editor)
    }
    this.syncNoteControls()
  }

  savePrivateNote(editor) {
    if (!editor.editable || !this.noteEditors.includes(editor) ||
        editor.input.value === editor.saved || this.currentDocument?.revision !== editor.revision) return
    const revision = editor.revision
    const value = editor.input.value
    this.run(async () => {
      try {
        const result = await this.request(this.path("/revisions/" + revision.number + "/notes"), "PATCH", {
          package_digest: revision.package_digest, requirement_id: editor.id,
          base_version: editor.version, private_note: value
        })
        if (this.currentDocument?.revision !== revision || result.document_number !== revision.number ||
            result.package_digest !== revision.package_digest) throw new Error("conflict")
        const saved = result.notes[editor.id] || { note: "", version: 0 }
        editor.saved = saved.note
        editor.version = saved.version
        editor.input.value = saved.note
        editor.error = ""
        editor.input.dispatchEvent(new Event("input", { bubbles: true }))
      } catch (error) {
        // Never retry or overwrite a conflicting revision. Preserve the text
        // until the owner explicitly discards or resolves it.
        editor.error = this.t(error.message === "conflict" ? "private_note_conflict" : "private_note_error")
        throw error
      }
    }, true)
  }

  renderDocument(target, raw, presentation, audience) {
    target.replaceChildren()
    if (!presentation || !Array.isArray(presentation.blocks)) {
      target.append(this.node("pre", raw, "wa-inv-workspace__doc"))
      return
    }
    target.append(this.node("h4", presentation.title, "wa-inv-workspace__document-title"))
    const reader = this.node("div", "", "wa-inv-workspace__reader")
    reader.dataset.controller = "wa-document-reader"
    reader.dataset.waDocumentReaderLabelValue = this.t("document_sections")
    reader.dataset.waDocumentReaderPreviousValue = this.t("previous_section")
    reader.dataset.waDocumentReaderNextValue = this.t("next_section")
    target.append(reader)
    for (const block of presentation.blocks) {
      const card = this.node("section", "", "wa-inv-workspace__requirement")
      card.dataset.waDocumentReaderTarget = "section"
      card.dataset.requirementId = block.id
      const heading = this.node("div", "", "wa-inv-workspace__requirement-head")
      const title = this.node("h5", "", "wa-inv-workspace__requirement-title")
      title.append(this.glyph(block.section_icon || "file-earmark-text", true),
        this.node("span", block.id + " · " + block.section_label))
      const state = this.node("span", block.status_label, "wa-inv-workspace__requirement-state")
      state.dataset.requirementStatus = block.status || ""
      heading.append(title, state)
      card.append(heading)
      const owner = audience === "owner"
      const human = this.documentField(block.human, [], block.human_parts || [])
      const technical = this.documentField(block.technical, block.technology_mentions, block.technical_parts || [])
      const primary = owner ? technical : human
      primary.classList.add("wa-inv-workspace__primary-field")
      const primaryHeading = this.node("h6", "", "wa-inv-workspace__primary-heading")
      primaryHeading.append(this.glyph(owner ? "code-slash" : "person"),
        this.node("span", owner ? presentation.technical_label : presentation.human_label))
      primary.prepend(primaryHeading)
      card.append(primary)
      if (Array.isArray(block.decision_options) && block.decision_options.length) {
        const group = this.node("div", "", "wa-inv-workspace__document-field wa-inv-workspace__decision-preview")
        const list = this.node("ul", "", "wa-inv-workspace__decision-list")
        for (const label of block.decision_options) {
          const item = this.node("li")
          item.append(this.glyph("circle"), this.node("span", label))
          list.append(item)
        }
        group.append(this.node("strong", block.decision_label))
        if (block.decision_hint) group.append(this.node("p", block.decision_hint, "rc-hint"))
        group.append(list)
        card.append(group)
      }
      card.append(this.documentDisclosure(
        owner ? presentation.human_label : presentation.technical_label,
        owner ? "person" : "code-slash", owner ? human : technical,
        "wa-inv-workspace__secondary"))
      reader.append(card)
    }
    target.append(this.documentDisclosure(this.t("document_source"), "file-earmark-text",
      this.documentPaper(raw, presentation, audience), "wa-inv-workspace__document-source"))
  }

  async loadPreview(number) {
    this.clearDelivery()
    if (!Number.isSafeInteger(number) || number < 1) throw new Error("error")
    const result = await this.request(this.path("/revisions/" + number + "/preview"))
    this.currentDocument = result
    this.prefillDelivery(result)
    this.renderDocument(this.clientDocTarget, result.documents.client, result.presentation, "client")
    this.renderDocument(this.ownerDocTarget, result.documents.owner, result.presentation, "owner")
    this.noteEditors = []
    let privateNotes = null
    try {
      privateNotes = await this.request(this.path("/revisions/" + number + "/notes"))
    } catch (_) {
      // Document remains readable if notes cannot be loaded. Fail closed for edits.
    }
    this.attachPrivateNotes(result, privateNotes)
    this.clientDownloadTarget.href = this.urlValue + this.path("/revisions/" + number + "/client")
    this.ownerDownloadTarget.href = this.urlValue + this.path("/revisions/" + number + "/owner")
    this.documentsTarget.hidden = false
    this.documentNoticeTarget.textContent = result.revision.source_digest === this.sourceDigest ? "" : this.t("stale")
    this.blocksTarget.replaceChildren()
    result.blocks.forEach(block => {
      const label = this.node("label", "", "wa-inv-workspace__option")
      const input = document.createElement("input")
      input.type = "checkbox"
      input.value = block.id
      label.append(input, this.node("span", block.id + " · " + block.human))
      this.blocksTarget.append(label)
    })
    this.updateEditVisibility()
  }

  updateEditVisibility() {
    const current = this.currentDocument?.revision
    this.editFormTarget.hidden = !(this.providerEnabledValue && current && this.latest && current.number === this.latest.number &&
      current.source_digest === this.sourceDigest && this.draft.ai_budget.authorized && !this.pending() && !this.hasUnsavedAnswers())
    this.discardPendingTarget.hidden = !["pending", "candidate"].includes(this.draft.refinement_status) || Boolean(this.candidate)
    this.syncDeliveryControls()
  }

  prefillDelivery(result) {
    if (!this.deliveryReady()) return
    const defaults = result.delivery_defaults || {}
    if (!this.deliveryEmailTarget.value && typeof defaults.recipient_email === "string") {
      this.deliveryEmailTarget.value = defaults.recipient_email
    }
    if (!this.deliveryCategoryTarget.value &&
        Array.from(this.deliveryCategoryTarget.options).some(option => option.value && option.value === defaults.project_type)) {
      this.deliveryCategoryTarget.value = defaults.project_type
    }
    this.syncSelects()
  }

  deliveryReady() {
    const current = this.currentDocument?.revision
    return Boolean(this.draft?.state === "ready" && current && this.latest &&
      current.number === this.latest.number && current.source_digest === this.sourceDigest &&
      !this.pending() && !this.selectionEditing && !this.hasUnsavedAnswers() && !this.hasDirtyNotes())
  }

  clearDelivery() {
    this.delivery = null
    this.deliveryReviewTarget.hidden = true
    this.deliveryIdentityTarget.textContent = ""
    this.deliveryDocumentTarget.textContent = ""
    this.deliverySendTarget.disabled = true
    this.deliveryStatusTarget.textContent = ""
    this.deliveryReceiptTarget.hidden = true
    this.deliveryReceiptTarget.removeAttribute("href")
  }

  syncDeliveryControls() {
    const ready = this.deliveryReady()
    this.deliveryPanelTarget.hidden = !ready
    this.deliverySendTarget.disabled = !ready || this.busy || !this.delivery
  }

  prepareDelivery(event) {
    event.preventDefault()
    if (this.busy || !this.deliveryReady()) return
    this.clearDelivery()
    this.run(async () => {
      const result = await this.post("delivery_review", {
        recipient_email: this.deliveryEmailTarget.value.trim(),
        project_type: this.deliveryCategoryTarget.value
      })
      const current = this.currentDocument.revision
      if (result.draft_id !== this.draft.id || result.draft_revision !== this.draft.revision ||
          result.document_number !== current.number || result.package_digest !== current.package_digest ||
          result.client_digest !== current.client_digest || result.client_document !== this.currentDocument.documents.client ||
          result.project_type !== this.deliveryCategoryTarget.value ||
          result.recipient_email !== this.deliveryEmailTarget.value.trim().toLowerCase() ||
          typeof result.review_token !== "string") throw new Error("conflict")
      this.delivery = result
      this.deliveryIdentityTarget.textContent = result.recipient_email + " · " +
        this.deliveryCategoryTarget.selectedOptions[0].textContent + " · " + this.t("version_prefix") + " " + result.document_number
      this.renderDocument(this.deliveryDocumentTarget, result.client_document, this.currentDocument.presentation, "client")
      this.deliveryReviewTarget.hidden = false
    })
  }

  async sendDelivery() {
    const review = this.delivery
    const source = location.href
    const current = () => this.connected && !this.busy && this.deliveryReady() &&
      this.delivery === review && Boolean(review) && location.href === source &&
      review.recipient_email === this.deliveryEmailTarget.value.trim().toLowerCase() &&
      review.project_type === this.deliveryCategoryTarget.value &&
      review.draft_revision === this.draft.revision &&
      review.document_number === this.currentDocument.revision.number &&
      review.client_digest === this.currentDocument.revision.client_digest
    if (!current()) return
    const approved = await requestConfirmation(document, {
      kind: "send",
      title: this.t("delivery_heading"),
      message: this.t("delivery_confirm") + " " + this.deliveryIdentityTarget.textContent +
        "\n" + this.t("delivery_consent"),
      cancel: this.t("delivery_cancel"), approve: this.t("send"), isCurrent: current
    })
    if (!approved || !current()) return
    this.run(async () => {
      // Keep the same token on an uncertain network response. Never retry
      // automatically; another explicit confirmation replays the same key.
      const result = await this.post("deliver", { review_token: review.review_token, share_approved: true })
      if (!Number.isSafeInteger(result.invitation_id) || result.invitation_id < 1 ||
          typeof result.redirect_url !== "string" || !result.redirect_url.startsWith("/") ||
          result.redirect_url.startsWith("//")) throw new Error("error")
      const url = new URL(result.redirect_url, location.origin)
      if (url.origin !== location.origin) throw new Error("error")
      this.clearDelivery()
      this.deliveryStatusTarget.textContent = this.t("delivery_done")
      this.deliveryReceiptTarget.href = url.href
      this.deliveryReceiptTarget.hidden = false
      this.notifyCanonicalSave()
    })
  }

  refine(event) {
    event.preventDefault()
    if (this.busy || !this.currentDocument) return
    const ids = Array.from(this.blocksTarget.querySelectorAll("input:checked"), input => input.value)
    if (!ids.length) { this.statusTarget.textContent = this.t("select_required"); return }
    const instruction = this.instructionTarget.value.trim()
    const base = this.currentDocument.revision
    this.run(async () => {
      const result = await this.post("refine", { base_number: base.number, base_digest: base.package_digest, block_ids: ids, instruction })
      this.setDraft(result.draft)
      this.renderCandidate(result.candidate)
    })
  }

  async recoverCandidate() {
    const result = await this.post("refinement_candidate")
    this.setDraft(result.draft)
    this.renderCandidate(result.candidate)
  }

  renderCandidate(candidate) {
    this.candidate = candidate
    this.candidatePanelTarget.hidden = !candidate
    this.diffTarget.replaceChildren()
    if (candidate) {
      if (!candidate.changes.length) this.diffTarget.append(this.node("p", this.t("no_changes")))
      candidate.changes.forEach(change => {
        const block = this.node("section", "", "wa-inv-workspace__question")
        block.append(this.node("h4", change.id, "h6"),
          this.node("p", this.t("before") + ": " + change.before.human + "\n" + change.before.technical + "\n" + change.before.status, "wa-inv-workspace__diff"),
          this.node("p", this.t("after") + ": " + change.after.human + "\n" + change.after.technical + "\n" + change.after.status, "wa-inv-workspace__diff"))
        this.diffTarget.append(block)
      })
      this.renderDocument(this.candidateClientTarget, candidate.documents.client, candidate.presentation, "client")
      this.renderDocument(this.candidateOwnerTarget, candidate.documents.owner, candidate.presentation, "owner")
    } else {
      this.candidateClientTarget.textContent = ""
      this.candidateOwnerTarget.textContent = ""
    }
    this.updateEditVisibility()
  }

  apply() {
    if (!this.candidate) return
    const digest = this.candidate.candidate_digest
    this.run(async () => {
      const result = await this.post("apply_refinement", { candidate_digest: digest })
      this.setDraft(result.draft)
      this.renderCandidate(null)
      this.instructionTarget.value = ""
      await this.loadDocuments()
    })
  }

  discard() {
    this.run(async () => {
      const result = await this.post("discard_refinement")
      this.setDraft(result.draft)
      this.renderCandidate(null)
    })
  }

  refresh() {
    this.run(async () => {
      this.setDraft(await this.request(this.path()))
      await this.loadSelectionRecovery()
      if (["generating", "failed"].includes(this.draft.state)) this.setDraft(await this.post("recover"))
      if (this.draft.composition_status === "pending") {
        const result = await this.post("recover_composition")
        this.setDraft(result.draft)
      }
      await this.loadDocuments()
      if (["pending", "candidate"].includes(this.draft.refinement_status)) await this.recoverCandidate()
      else this.renderCandidate(null)
    })
  }
}
