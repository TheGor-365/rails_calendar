import { Controller } from "@hotwired/stimulus"

// Private single-screen composer. Paid requests originate only from an
// explicit action in this connected screen and a current server authorization.
// Never resume paid work automatically on connect/reload or retry on failure.
export default class extends Controller {
  static values = { url: String, copy: Object, locale: String, catalog: Object }
  static targets = ["status", "resume", "createForm", "title", "goal", "language",
    "categories", "selectionDetails", "operations", "scopes", "situations", "createButton",
    "savedTask", "savedTitle", "savedGoal", "budgetPanel", "budgetStatus", "budgetForm",
    "budget", "revoke", "workPanel", "progress", "questions", "discover", "followup",
    "compose", "documents", "versions", "documentNotice", "clientDoc", "ownerDoc",
    "clientDownload", "ownerDownload", "editForm", "blocks", "instruction", "candidatePanel",
    "diff", "candidateClient", "candidateOwner", "discardPending"]

  connect() {
    this.connected = true
    this.unsavedAnswers = new Map()
    this.renderSelection()
    this.run(async () => {
      await this.loadList()
      const id = new URLSearchParams(location.search).get("draft_id")
      if (id && /^[1-9][0-9]*$/.test(id)) await this.loadDraft(id)
    })
  }

  disconnect() {
    this.connected = false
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
    if (!response.ok || payload === null) {
      // Only accept the current draft returned by an authenticated action.
      if (payload?.draft && payload.draft.id === this.draft?.id) this.setDraft(payload.draft)
      else if (payload?.state && payload.id === this.draft?.id) this.setDraft(payload)
      throw new Error(response.status === 409 ? "conflict" : "error")
    }
    return payload
  }

  async run(work) {
    if (this.busy || !this.connected) return
    this.busy = true
    this.element.setAttribute("aria-busy", "true")
    const disabled = Array.from(this.element.querySelectorAll("button:not(:disabled), input:not(:disabled), textarea:not(:disabled), select:not(:disabled)"))
    disabled.forEach(node => { node.disabled = true })
    this.statusTarget.textContent = this.t("loading")
    try {
      await work()
      if (this.connected) this.statusTarget.textContent = ""
    } catch (error) {
      if (this.connected) this.statusTarget.textContent = this.t(error.message === "conflict" ? "conflict" : "error")
    } finally {
      disabled.forEach(node => { node.disabled = false })
      this.busy = false
      if (this.connected) {
        this.element.setAttribute("aria-busy", "false")
        this.syncQuestionControls()
        this.syncSelection()
        this.syncSelects()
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

  async loadList() {
    const list = await this.request()
    const selected = String(this.draft?.id || "")
    this.resumeTarget.replaceChildren(new Option(this.t("new_draft"), ""))
    list.forEach(item => this.resumeTarget.add(new Option(item.title, String(item.id))))
    this.resumeTarget.value = selected
    this.syncSelects()
  }

  rememberId(id) {
    const url = new URL(location.href)
    if (id) url.searchParams.set("draft_id", String(id))
    else url.searchParams.delete("draft_id")
    history.replaceState(history.state, "", url)
  }

  async loadDraft(id) {
    const draft = await this.request("/" + id)
    this.resetDocuments()
    this.setDraft(draft)
    this.resumeTarget.value = String(draft.id)
    this.rememberId(draft.id)
    await this.loadDocuments()
    if (draft.refinement_status === "candidate") await this.recoverCandidate()
  }

  resume(event) {
    const id = event.target.value
    this.run(async () => {
      if (id) await this.loadDraft(id)
      else {
        this.draft = null
        this.creationKey = null
        this.resetDocuments()
        this.createFormTarget.hidden = false
        this.savedTaskTarget.hidden = true
        this.budgetPanelTarget.hidden = true
        this.workPanelTarget.hidden = true
        this.titleTarget.value = ""
        this.goalTarget.value = ""
        this.renderSelection()
        this.rememberId(null)
      }
    })
  }

  create(event) {
    event.preventDefault()
    if (this.busy) return
    const fields = { locale: this.languageTarget.value, selection: this.selectionPayload() }
    if (!fields.selection) { this.statusTarget.textContent = this.t("selection_required"); return }
    this.run(async () => {
      if (!this.creationKey) this.creationKey = Array.from(crypto.getRandomValues(new Uint8Array(16)), b => b.toString(16).padStart(2, "0")).join("")
      const draft = await this.request("", "POST", { ...fields, creation_key: this.creationKey })
      this.creationKey = null
      this.resetDocuments()
      this.setDraft(draft)
      this.rememberId(draft.id)
      await this.loadList()
    })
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
    label.append(input, text)
    input.addEventListener("change", () => { if (callback) callback(); this.syncSelection() })
    container.append(label)
    return input
  }

  renderSelection() {
    this.categoriesTarget.replaceChildren()
    this.operationsTarget.replaceChildren()
    this.scopesTarget.replaceChildren()
    this.situationsTarget.replaceChildren()
    this.selectionDetailsTarget.hidden = true
    this.catalogValue.categories.forEach(category =>
      this.choice(this.categoriesTarget, category, "inv-category", false, () => this.chooseCategory(category)))
    this.catalogValue.scopes.forEach(item => this.choice(this.scopesTarget, item, "inv-scope"))
    this.catalogValue.situations.forEach(item => this.choice(this.situationsTarget, item, "inv-situation"))
    this.syncSelection()
  }

  chooseCategory(category) {
    this.operationsTarget.replaceChildren()
    category.operations.forEach(item => this.choice(this.operationsTarget, item, "inv-operation", true))
    this.selectionDetailsTarget.hidden = false
  }

  selectionPayload() {
    const category = this.categoriesTarget.querySelector("input:checked")?.value
    const operations = Array.from(this.operationsTarget.querySelectorAll("input:checked"), input => input.value)
    const scope = this.scopesTarget.querySelector("input:checked")?.value
    const situation = this.situationsTarget.querySelector("input:checked")?.value
    if (!category || !operations.length || !scope || !situation) return null
    return { catalog_digest: this.catalogValue.digest, category_id: category, operations, scope, situation,
      notes: this.goalTarget.value.trim(), title: this.titleTarget.value.trim() }
  }

  syncSelection() {
    this.createButtonTarget.disabled = this.busy || !this.selectionPayload()
  }

  money(ticks) { return "$" + (Number(ticks || 0) / 10000000000).toFixed(2) }

  pending() {
    return this.draft.state === "generating" || this.draft.composition_status === "pending" ||
      ["pending", "candidate"].includes(this.draft.refinement_status)
  }

  setDraft(draft) {
    this.draft = draft
    this.createFormTarget.hidden = true
    this.savedTaskTarget.hidden = false
    this.savedTitleTarget.textContent = draft.title
    this.savedGoalTarget.textContent = draft.goal
    this.budgetPanelTarget.hidden = false
    this.workPanelTarget.hidden = false
    const budget = draft.ai_budget
    this.budgetStatusTarget.textContent = [
      budget.authorized ? this.t("authorized") : this.t("not_authorized"),
      this.t("billed") + " " + this.money(budget.billed_ticks),
      this.t("held") + " " + this.money(budget.held_ticks),
      this.t("remaining") + " " + this.money(budget.remaining_ticks)
    ].join(" · ")
    this.budgetFormTarget.hidden = this.pending()
    if (budget.limit_ticks) this.budgetTarget.value = String(Math.round(budget.limit_ticks / 100000000))
    this.syncSelects()
    this.revokeTarget.hidden = !budget.authorized || this.pending()
    let progress = this.t("state_" + draft.state) + " · " + Object.keys(draft.answers).length + "/" + draft.questions.length
    if (this.pending()) progress += " · " + this.t("pending")
    if ([draft.composition_status, draft.refinement_status].includes("budget_blocked")) progress += " · " + this.t("budget_blocked")
    this.progressTarget.textContent = progress
    this.discoverTarget.hidden = draft.state !== "draft" || !budget.authorized || this.pending()
    this.followupTarget.hidden = draft.state !== "ready" || draft.discovery_round !== 1 || !draft.questions.length || !budget.authorized || this.pending()
    this.composeTarget.hidden = draft.state !== "ready" || !budget.authorized || this.pending()
    this.renderQuestions()
    this.updateEditVisibility()
  }

  authorize(event) {
    event.preventDefault()
    const limit = Number(this.budgetTarget.value)
    this.run(async () => {
      this.setDraft(await this.post("authorize_ai", { limit_cents: limit, paid_consent: true }))
      if (this.draft.state === "draft") await this.generateQuestions("discover")
      else if (this.draft.state === "ready" && !this.currentDocument) await this.generateDocuments()
    })
  }

  revoke() {
    this.run(async () => this.setDraft(await this.post("revoke_ai")))
  }

  discover() { this.run(() => this.generateQuestions("discover")) }
  followup() { this.run(() => { if (this.hasUnsavedAnswers()) throw new Error("conflict"); return this.generateQuestions("followup") }) }
  compose() { this.run(() => this.generateDocuments()) }

  async generateQuestions(action) {
    this.setDraft(await this.post(action))
    if (this.draft.state === "ready" && this.draft.ai_budget.authorized) await this.generateDocuments()
  }

  async generateDocuments() {
    if (this.hasUnsavedAnswers()) throw new Error("conflict")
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

  renderQuestions() {
    this.questionsTarget.replaceChildren()
    this.draft.questions.forEach(card => {
      const fieldset = this.node("fieldset", "", "wa-inv-workspace__question")
      fieldset.append(this.node("legend", card.text))
      const key = this.draft.id + ":" + card.id
      const existing = this.unsavedAnswers.get(key) || this.draft.answers[card.id] || { selected: [], custom: "", unknown: false }
      const inputs = card.options.map(option => {
        const label = this.node("label", "", "wa-inv-workspace__option")
        const input = document.createElement("input")
        input.type = card.multiple ? "checkbox" : "radio"
        input.name = "inv-answer-" + card.id
        input.value = option
        input.checked = existing.selected.includes(option)
        label.append(input, this.node("span", option))
        fieldset.append(label)
        return input
      })
      const customLabel = this.node("label", this.t("custom"), "rc-field-label")
      const custom = document.createElement("textarea")
      custom.className = "rc-input"
      custom.rows = 2
      custom.maxLength = 600
      custom.value = existing.custom
      customLabel.append(custom)
      fieldset.append(customLabel)
      const actions = this.node("div", "", "wa-inv-workspace__actions mt-2")
      const answer = () => ({ selected: inputs.filter(input => input.checked).map(input => input.value), custom: custom.value.trim(), unknown: false })
      const remember = () => this.unsavedAnswers.set(key, answer())
      custom.addEventListener("input", remember)
      inputs.forEach(input => input.addEventListener("change", remember))
      const save = () => {
        const value = answer()
        if (!value.selected.length && !value.custom) {
          this.statusTarget.textContent = this.t("answer_required")
          return
        }
        this.saveAnswer(card.id, value)
      }
      // Single-choice answers save immediately; multi-select/free text need
      // an explicit completion to avoid generating from a partial answer.
      if (!card.multiple) inputs.forEach(input => input.addEventListener("change", save))
      const unknown = this.button(this.t("unknown"), () => this.saveAnswer(card.id, { selected: [], custom: "", unknown: true }))
      unknown.setAttribute("aria-pressed", String(existing.unknown))
      actions.append(unknown, this.button(this.t("save_answer"), save, true))
      fieldset.append(actions)
      fieldset.disabled = this.busy || !["questions", "ready"].includes(this.draft.state) || this.pending()
      this.questionsTarget.append(fieldset)
    })
  }

  syncQuestionControls() {
    if (!this.draft) return
    this.questionsTarget.querySelectorAll("fieldset").forEach(fieldset => {
      fieldset.disabled = this.busy || !["questions", "ready"].includes(this.draft.state) || this.pending()
    })
  }

  hasUnsavedAnswers() {
    return this.draft && this.draft.questions.some(card => this.unsavedAnswers.has(this.draft.id + ":" + card.id))
  }

  saveAnswer(id, answer) {
    this.run(async () => {
      const previouslyReady = this.draft.state === "ready"
      const updated = await this.request(this.path("/answer"), "PATCH", { revision: this.draft.revision, question_id: id, answer })
      this.unsavedAnswers.delete(this.draft.id + ":" + id)
      this.setDraft(updated)
      await this.loadDocuments()
      if (!previouslyReady && this.draft.state === "ready" && this.draft.ai_budget.authorized && !this.hasUnsavedAnswers()) await this.generateDocuments()
    })
  }

  resetDocuments() {
    this.currentDocument = null
    this.candidate = null
    this.latest = null
    this.documentsTarget.hidden = true
    this.candidatePanelTarget.hidden = true
    this.editFormTarget.hidden = true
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
    this.run(() => this.loadPreview(number))
  }

  async loadPreview(number) {
    if (!Number.isSafeInteger(number) || number < 1) throw new Error("error")
    const result = await this.request(this.path("/revisions/" + number + "/preview"))
    this.currentDocument = result
    this.clientDocTarget.textContent = result.documents.client
    this.ownerDocTarget.textContent = result.documents.owner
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
    this.editFormTarget.hidden = !(current && this.latest && current.number === this.latest.number &&
      current.source_digest === this.sourceDigest && this.draft.ai_budget.authorized && !this.pending())
    this.discardPendingTarget.hidden = !["pending", "candidate"].includes(this.draft.refinement_status) || Boolean(this.candidate)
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
      this.candidateClientTarget.textContent = candidate.documents.client
      this.candidateOwnerTarget.textContent = candidate.documents.owner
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
