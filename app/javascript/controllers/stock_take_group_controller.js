import { Controller } from "@hotwired/stimulus"

// Manages the stock take count sheet (in_progress state):
//   - Auto-saves counts 1.5 s after the user stops typing
//   - Group-by buttons, sort headers and Confirm wait for any pending save first
export default class extends Controller {
  static targets = ["form", "status"]
  static values  = { saveUrl: String }

  connect() {
    this._timer  = null
    this._saving = null   // the running save's promise
    this._dirty  = false

    if (this.hasFormTarget) {
      this.formTarget.addEventListener("input",  this._onInput.bind(this))
      this.formTarget.addEventListener("change", this._onInput.bind(this))
    }
  }

  disconnect() {
    clearTimeout(this._timer)
  }

  // data-action="click->stock-take-group#switchGroup" on every group-by and sort link
  async switchGroup(event) {
    if (!this._pending) return  // nothing pending — navigate normally

    event.preventDefault()
    const destination = event.currentTarget.href
    if (await this._flush()) window.location.href = destination
  }

  // data-action="submit->stock-take-group#confirmComplete" on the Confirm form.
  // Completing applies the saved counts, so whatever is still being typed is
  // saved first; if that fails the take stays open with the error showing.
  async confirmComplete(event) {
    if (!this._pending) return

    event.preventDefault()
    if (this._confirming) return
    this._confirming = true
    const form = event.target
    const submitter = event.submitter
    const saved = await this._flush()
    this._confirming = false
    if (saved) {
      form.requestSubmit(submitter)
    } else if (this.hasStatusTarget) {
      this.statusTarget.scrollIntoView({ block: "center" })
    }
  }

  // ── private ────────────────────────────────────────────────────────────────

  get _pending() { return this._dirty || !!this._saving }

  _onInput() {
    this._dirty = true
    this._setStatus("unsaved")
    clearTimeout(this._timer)
    this._timer = setTimeout(() => this._saveNow(), 1500)
  }

  // Saves until nothing is pending, including what was typed while an earlier
  // save was still on its way. False as soon as a save fails.
  async _flush() {
    clearTimeout(this._timer)
    while (this._pending) {
      if (!(await this._saveNow())) return false
    }
    return true
  }

  // One save at a time: a call made while one is running gets that one.
  _saveNow() {
    if (!this.hasFormTarget) return Promise.resolve(false)
    this._saving ||= this._save().finally(() => { this._saving = null })
    return this._saving
  }

  async _save() {
    this._setStatus("saving")
    const form = this.formTarget
    const data = new FormData(form)
    this._dirty = false  // typing from here on is not in this save

    let ok = false
    try {
      const resp = await fetch(this.saveUrlValue || form.action, {
        method: "POST",
        headers: {
          "X-CSRF-Token": document.querySelector('meta[name="csrf-token"]')?.content || "",
          "X-Requested-With": "XMLHttpRequest",
          "Accept": "text/html, application/json"
        },
        body: data,
        redirect: "follow"
      })
      ok = resp.ok
    } catch {
      ok = false
    }

    if (!ok) {
      this._dirty = true
      this._setStatus("error")
    } else if (this._dirty) {
      this._setStatus("unsaved")
      // Its own timer may have fired during this save and been handed this one.
      clearTimeout(this._timer)
      this._timer = setTimeout(() => this._saveNow(), 1500)
    } else {
      this._setStatus("saved")
      setTimeout(() => { if (!this._pending) this._setStatus("idle") }, 2500)
    }
    return ok
  }

  _setStatus(state) {
    if (!this.hasStatusTarget) return
    const map = {
      idle:    ["", ""],
      unsaved: ["Unsaved…",       "text-amber-600"],
      saving:  ["Saving…",        "text-gray-400"],
      saved:   ["✓ Saved",        "text-emerald-600"],
      error:   ["⚠ Save failed",  "text-red-600"]
    }
    const [text, cls] = map[state] || map.idle
    this.statusTarget.textContent = text
    this.statusTarget.className   = `text-xs font-semibold transition-colors ${cls}`
  }
}
