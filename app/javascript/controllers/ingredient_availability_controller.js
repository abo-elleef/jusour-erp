import { Controller } from "@hotwired/stimulus"

// Ingredient × location grid. "All locations" means every current and future
// location, so those rows show every box ticked. Unchecking one box turns that
// flag off and leaves the other locations checked — the ingredient stays
// available everywhere it was, minus the box you cleared. Column headers do
// the same for every row on the page.
//
// On phones each row is folded to its name and a summary line; toggleRow opens it.

// Where the user was when they saved, so the reloaded page returns there.
// Module level: the save's redirect builds a new controller.
let savedPlace = null

export default class extends Controller {
  static targets = ["row", "column", "allColumn", "scroller", "save", "unsaved", "unsavedCount"]
  static values = { everywhere: String, nowhere: String }

  connect() {
    this.rowTargets.forEach((row) => this.refreshRow(row))
    this.refreshUnsaved()
    this.refreshHeaders()
    this.restorePlace()
  }

  toggleRow(event) {
    this.toggleOpen(event.currentTarget, event.currentTarget.closest("tr"))
  }

  toggleBulk(event) {
    this.toggleOpen(event.currentTarget, event.currentTarget.closest(".access-grid"))
  }

  toggleOpen(button, box) {
    const open = box.toggleAttribute("data-open")
    button.setAttribute("aria-expanded", String(open))
  }

  rememberPlace() {
    savedPlace = {
      page: this.pageScroller?.scrollTop || 0,
      grid: this.scrollerTarget.scrollTop,
      open: this.rowTargets.filter((row) => row.hasAttribute("data-open")).map((row) => this.allBox(row)?.id)
    }
  }

  restorePlace() {
    if (!savedPlace) return

    const { page, grid, open } = savedPlace
    savedPlace = null
    // Folded rows would shift the list under the user, so the open ones reopen.
    this.rowTargets.filter((row) => open.includes(this.allBox(row)?.id)).forEach((row) => {
      this.toggleOpen(row.querySelector("[data-name-cell] button"), row)
    })
    const restore = () => {
      if (this.pageScroller) this.pageScroller.scrollTop = page
      if (this.hasScrollerTarget) this.scrollerTarget.scrollTop = grid
    }
    // Turbo resets the scroll position after it renders the page.
    document.addEventListener("turbo:load", restore, { once: true })
  }

  get pageScroller() {
    return this.element.closest("main")
  }

  toggleAll(event) {
    const row = event.target.closest("tr")
    this.applyAll(row, event.target.checked)
    this.mark(row)
    this.refreshHeaders()
  }

  toggleLocation(event) {
    const row = event.target.closest("tr")
    const all = this.allBox(row)
    if (all?.checked && !event.target.checked) {
      all.checked = false
      this.setImplied(row, false)
    }
    this.mark(row)
    this.refreshHeaders()
  }

  toggleAllColumn(event) {
    const on = event.target.checked
    this.rowTargets.forEach((row) => {
      const all = this.allBox(row)
      if (!all || all.checked === on) return

      all.checked = on
      this.applyAll(row, on)
      this.mark(row)
    })
    this.refreshHeaders()
  }

  toggleColumn(event) {
    const id = event.target.dataset.locationId
    const on = event.target.checked
    this.rowTargets.forEach((row) => {
      const all = this.allBox(row)
      const box = this.locationBox(row, id)
      if (!box) return

      let changed = false
      if (!on && all?.checked) {
        all.checked = false
        this.setImplied(row, false)
        changed = true
      }
      if (box.checked !== on) {
        box.checked = on
        changed = true
      }
      if (changed) this.mark(row)
    })
    this.refreshHeaders()
  }

  supplyChanged(event) {
    this.mark(event.target.closest("tr"))
  }

  // Sets the supplying kitchen for every row listed, then goes back to its
  // prompt so the same choice can be made again.
  setSupplyColumn(event) {
    const value = event.target.value
    event.target.value = "-"
    if (value === "-") return

    this.rowTargets.forEach((row) => {
      const select = row.querySelector("[data-role='supply']")
      if (!select || select.value === value) return

      select.value = value
      this.mark(row)
    })
  }

  applyAll(row, on) {
    if (!row) return

    if (on) this.locationBoxes(row).forEach((box) => { box.checked = true })
    this.setImplied(row, on)
  }

  setImplied(row, on) {
    this.locationBoxes(row).forEach((box) => box.classList.toggle("opacity-50", on))
  }

  refreshHeaders() {
    if (this.hasAllColumnTarget) {
      const states = this.rowTargets.map((row) => this.allBox(row)?.checked)
      this.setHeader(this.allColumnTarget, states)
    }
    this.columnTargets.forEach((header) => {
      const states = this.rowTargets.map((row) => {
        if (this.allBox(row)?.checked) return true

        return this.locationBox(row, header.dataset.locationId)?.checked || false
      })
      this.setHeader(header, states)
    })
  }

  setHeader(header, states) {
    if (states.length === 0) return

    const allOn = states.every(Boolean)
    header.checked = allOn
    header.indeterminate = !allOn && states.some(Boolean)
  }

  mark(row) {
    if (!row) return

    this.refreshRow(row)
    this.refreshUnsaved()
  }

  // Compared with what the server sent, so putting a row back clears its mark.
  refreshRow(row) {
    row.toggleAttribute("data-changed", this.rowChanged(row))

    const summary = row.querySelector("[data-role='summary']")
    if (!summary) return

    const names = this.locationBoxes(row).filter((box) => box.checked).map((box) => box.dataset.name)
    const all = this.allBox(row)?.checked
    summary.dataset.scope = all ? "all" : (names.length ? "limited" : "none")
    summary.textContent = all ? this.everywhereValue : (names.join(" · ") || this.nowhereValue)
  }

  rowChanged(row) {
    const all = this.allBox(row)
    const supply = row.querySelector("[data-role='supply']")
    if (supply) {
      const original = [...supply.options].find((option) => option.defaultSelected)?.value || ""
      if (supply.value !== original) return true
    }
    if (!all) return false
    if (all.checked !== all.defaultChecked) return true

    return !all.checked && this.locationBoxes(row).some((box) => box.checked !== box.defaultChecked)
  }

  refreshUnsaved() {
    if (!this.hasSaveTarget) return

    const count = this.rowTargets.filter((row) => row.hasAttribute("data-changed")).length
    this.saveTarget.disabled = count === 0
    this.unsavedTarget.classList.toggle("hidden", count === 0)
    this.unsavedCountTarget.textContent = count
  }

  allBox(row) {
    return row?.querySelector("[data-role='all']")
  }

  locationBoxes(row) {
    return [...row.querySelectorAll("[data-role='location']")]
  }

  locationBox(row, id) {
    return this.locationBoxes(row).find((box) => box.value === id)
  }
}
