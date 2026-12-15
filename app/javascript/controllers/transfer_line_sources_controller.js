import { Controller } from "@hotwired/stimulus"

// Labels the lines whose item can only be sent from another central kitchen
// than the one chosen as the source. Display only: the server resolves the real
// source (Ingredient#dedicated_source_for) and this follows the same rule.
export default class extends Controller {
  static targets = ["from", "to", "row"]
  static values = { supply: Object, kitchens: Array }

  connect() {
    // A submitted line keeps its kitchen until either end of the transfer changes.
    this.savedFrom = this.fromTarget.value
    this.savedTo = this.toTarget.value
    this.refresh()
  }

  refresh() {
    this.rowTargets.forEach((row) => {
      const badge = row.querySelector("[data-transfer-line-source]")
      if (!badge) return

      const text = this.labelFor(row)
      badge.textContent = text
      badge.hidden = text === ""
    })
  }

  labelFor(row) {
    const ingredientId = row.querySelector("input[name*='[ingredient_id]']")?.value
    if (!ingredientId) return ""

    const from = this.fromTarget.value
    const to = this.toTarget.value
    if (row.dataset.sourceSettled === ingredientId && from === this.savedFrom && to === this.savedTo) {
      return row.dataset.sourceLabel || ""
    }

    const kitchen = this.supplyValue[ingredientId]
    if (!kitchen || !from || !to || kitchen.id === from) return ""
    if (!this.kitchensValue.includes(from) || this.kitchensValue.includes(to)) return ""

    return kitchen.label
  }
}
