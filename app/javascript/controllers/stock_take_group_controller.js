import { Controller } from "@hotwired/stimulus"

// Manages the stock take count sheet (in_progress state):
//   - Auto-saves counts 1.5 s after the user stops typing
//   - Each save refreshes the figures ([data-live]) in place: no reload, so the
//     page stays where it is and the fields keep their focus and typing
//   - Group-by buttons, sort headers and Confirm wait for any pending save first
export default class extends Controller {
  static targets = ["form", "status"]
  static values  = { saveUrl: String, labels: Object }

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

  // data-action="submit->stock-take-group#save" on the counts form: the Save
  // button (and Enter) save the same way as the autosave.
  save(event) {
    event.preventDefault()
    this._pending ? this._flush() : this._saveNow()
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
    let page = null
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
      if (resp.ok) {
        page = new DOMParser().parseFromString(await resp.text(), "text/html")
        // No count sheet in the answer means nothing was saved: signed out, or
        // the take was completed or cancelled in another tab.
        ok = !!page.getElementById(form.id)
      }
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
      // Skipped above when something was typed meanwhile: that save refreshes.
      this._refresh(page)
      this._setStatus("saved")
      setTimeout(() => { if (!this._pending) this._setStatus("idle") }, 2500)
    }
    return ok
  }

  // Copies the figures of the freshly rendered page into this one, by id.
  _refresh(page) {
    const field = this.element.contains(document.activeElement) ? document.activeElement : null
    const top = field?.getBoundingClientRect().top
    const inView = field && this._inView(field)

    this.element.querySelectorAll("[data-live]").forEach((el) => {
      const fresh = page.getElementById(el.id)
      if (!fresh) return
      if (el.className !== fresh.className) el.className = fresh.className
      if (el.dataset.live === "content" && el.innerHTML !== fresh.innerHTML) el.innerHTML = fresh.innerHTML
    })

    // Rows grow when their breakdown appears; keep the field being used still.
    if (!field?.isConnected) return
    const moved = field.getBoundingClientRect().top - top
    if (moved) this._scroller(field).scrollTop += moved
    // The button bar grows with its warnings and can cover the field.
    if (inView && !this._inView(field)) field.scrollIntoView({ block: "nearest", inline: "nearest" })
  }

  // Clear of the pinned column titles and total row, not only inside the box.
  _inView(field) {
    const box = this._scroller(field)
    const { top, bottom } = field.getBoundingClientRect()
    const edges = box === document.scrollingElement ? { top: 0, bottom: window.innerHeight } : box.getBoundingClientRect()
    const head = box.querySelector("thead")?.offsetHeight ?? 0
    const foot = box.querySelector("tfoot")?.offsetHeight ?? 0
    return top >= edges.top + head && bottom <= edges.bottom - foot
  }

  _scroller(el) {
    for (let node = el.parentElement; node; node = node.parentElement) {
      const scrolls = /auto|scroll/.test(getComputedStyle(node).overflowY)
      if (scrolls && node.scrollHeight > node.clientHeight) return node
    }
    return document.scrollingElement
  }

  _setStatus(state) {
    if (!this.hasStatusTarget) return
    const colors = {
      unsaved: "text-amber-600",
      saving:  "text-gray-500",
      saved:   "text-emerald-600",
      error:   "text-red-600"
    }
    this.statusTarget.textContent = this.labelsValue[state] ?? ""
    this.statusTarget.className   = `text-xs font-semibold transition-colors ${colors[state] ?? ""}`
  }
}
