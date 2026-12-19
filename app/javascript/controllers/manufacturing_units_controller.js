import { Controller } from "@hotwired/stimulus"

// Populates unit dropdowns (output yield + each input line) with the selected
// ingredient's available units. Existing selections are left untouched on load;
// options are only rebuilt when an ingredient picker changes. Works with both a
// native <select> (change event) and the searchable-select combobox
// (searchable-select:change custom event carrying the value in event.detail).
// Also prices each input line at its ingredient's standard cost and shows its
// share of the total input cost, recalculated as lines change.
export default class extends Controller {
  static targets = ["yieldUnit", "list", "template", "row", "mainField", "total"]
  static values = { units: Object, costs: Object, itemUrl: String }

  connect() {
    this.recalculate()
  }

  // Show the "main ingredient" picker only when the control mode is set to
  // main-ingredient-driven production.
  modeChanged(event) {
    if (!this.hasMainFieldTarget) return
    this.mainFieldTarget.classList.toggle("hidden", event.target.value !== "main_ingredient")
  }

  // Add a blank input line by cloning the template row (fresh index each time).
  add(event) {
    event.preventDefault()
    const content = this.templateTarget.innerHTML.replace(/NEW_RECORD/g, Date.now())
    this.listTarget.insertAdjacentHTML("beforeend", content)
    this.recalculate()
  }

  // Remove a line: persisted rows are flagged for destruction and hidden;
  // unsaved rows are dropped from the DOM entirely.
  remove(event) {
    event.preventDefault()
    const row = event.target.closest("[data-manufacturing-units-target='row']")
    const idField = row.querySelector("input[name*='[id]']")

    if (idField?.value) {
      row.querySelector("[data-manufacturing-units-target='destroy']").value = "1"
      // An inline style, because the row's md:grid class outranks "hidden".
      row.style.display = "none"
    } else {
      row.remove()
    }
    this.recalculate()
  }

  outputChanged(event) {
    this.updateItemLink(event)
    if (this.hasYieldUnitTarget) this.fill(this.yieldUnitTarget, this.ingredientIdFrom(event))
  }

  lineChanged(event) {
    this.updateItemLink(event)
    const row = event.target.closest("[data-mfg-line]")
    const unitSelect = row?.querySelector("[data-mfg-line-unit]")
    if (unitSelect) this.fill(unitSelect, this.ingredientIdFrom(event))
    this.recalculate()
  }

  // Cost of each visible line (quantity × unit factor × cost per base unit),
  // its share of the total, and the total.
  recalculate() {
    if (!this.hasListTarget) return
    const rows = Array.from(this.listTarget.querySelectorAll("[data-mfg-line]"))
      .filter((row) => row.querySelector("[data-manufacturing-units-target='destroy']")?.value !== "1")
    const priced = rows.map((row) => [row, this.lineCost(row)])
    const total = priced.reduce((sum, [, cost]) => sum + (cost || 0), 0)

    priced.forEach(([row, cost]) => {
      const costEl = row.querySelector("[data-mfg-line-cost]")
      const shareEl = row.querySelector("[data-mfg-line-share]")
      if (costEl) costEl.textContent = cost == null ? "—" : this.formatAmount(cost)
      if (shareEl) {
        shareEl.textContent = cost == null || total <= 0
          ? "—"
          : `${(cost / total * 100).toFixed(1)}%`
      }
    })
    if (this.hasTotalTarget) this.totalTarget.textContent = this.formatAmount(total)
  }

  // Cost in cents of one line, or null when no ingredient is picked yet.
  lineCost(row) {
    const ingredientId = row.querySelector("input[name*='[ingredient_id]']")?.value
    const data = ingredientId && this.costsValue[ingredientId]
    if (!data) return null
    const quantity = parseFloat(row.querySelector("[data-mfg-line-quantity]")?.value) || 0
    const unit = row.querySelector("[data-mfg-line-unit]")?.value
    const factor = data.factors[unit] ?? 1
    return Math.round(quantity * factor * data.cost)
  }

  formatAmount(cents) {
    return (cents / 100).toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 })
  }

  // Point the open icon beside a picker at the item now picked there.
  updateItemLink(event) {
    const link = event.target.closest("[data-mfg-item]")?.querySelector("[data-mfg-item-link]")
    if (!link) return
    const id = this.ingredientIdFrom(event)
    link.href = id ? this.itemUrlValue.replace("ITEM_ID", id) : "#"
    link.classList.toggle("invisible", !id)
  }

  ingredientIdFrom(event) {
    if (event.detail && event.detail.value != null) return event.detail.value
    return event.target.value
  }

  fill(select, ingredientId) {
    const options = this.unitsValue[ingredientId] || []
    select.innerHTML = ""
    options.forEach(([label, value]) => {
      const opt = document.createElement("option")
      opt.value = value
      opt.textContent = label
      select.appendChild(opt)
    })
  }
}
