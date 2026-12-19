import { Controller } from "@hotwired/stimulus"

// New stock take form: "count everything" vs "choose items".
//
// The picker is a searchable-select whose option list is narrowed here to the
// ingredients stocked at the chosen location (and whose main vendor is the chosen one,
// if any), minus the ones already picked. Each pick becomes a chip carrying a
// hidden ingredient_ids[] input. The server re-checks every id against the
// location, so this narrowing is only for the user's convenience.
export default class extends Controller {
  static targets = ["location", "supplier", "allSection", "pickedSection", "options", "chips", "empty", "count", "stockOnly"]
  static values = { ingredients: Array, removeLabel: String }

  connect() {
    this.picked = new Map()
    this.toggleScope()
    this.refreshOptions()
  }

  toggleScope() {
    const picking = this.itemScope === "picked"
    this.pickedSectionTarget.classList.toggle("hidden", !picking)
    this.allSectionTarget.classList.toggle("hidden", picking)
    // A hand-picked item is counted whatever its balance, so the stock
    // checkbox only applies to "count everything".
    this.stockOnlyTarget.disabled = picking
  }

  get itemScope() {
    const checked = this.element.querySelector("input[name='item_scope']:checked")
    return checked ? checked.value : "all"
  }

  // Location or vendor changed: drop picks that no longer fit, then re-narrow.
  filtersChanged() {
    for (const [id] of this.picked) {
      const ingredient = this.ingredientsValue.find((i) => String(i.value) === id)
      if (!ingredient || !this.matches(ingredient)) this.removeChip(id)
    }
    this.refreshOptions()
  }

  matches(ingredient) {
    const location = this.locationTarget.value
    const supplier = this.supplierTarget.value
    if (!location || !ingredient.locations.includes(location)) return false
    if (supplier && !ingredient.suppliers.includes(supplier)) return false
    return true
  }

  refreshOptions() {
    const options = this.ingredientsValue
      .filter((i) => this.matches(i) && !this.picked.has(String(i.value)))
      .map((i) => ({ value: i.value, label: i.label }))
    this.optionsTarget.dataset.searchableSelectOptions = JSON.stringify(options)
    this.renderCount()
  }

  // searchable-select:change — the user picked one ingredient.
  add(event) {
    const id = String(event.detail.value || "")
    if (!id || this.picked.has(id)) return

    const ingredient = this.ingredientsValue.find((i) => String(i.value) === id)
    if (!ingredient) return

    // Clear the picker before it re-syncs its text, so the box empties for the next pick.
    const hidden = event.target.querySelector("[data-searchable-select-target='hidden']")
    if (hidden) hidden.value = ""

    const chip = document.createElement("li")
    chip.dataset.ingredientId = id
    chip.className = "inline-flex items-center gap-1.5 rounded-full bg-amber-50 border border-amber-200 text-amber-900 text-sm ps-3 pe-1 py-1"
    chip.innerHTML = `<span></span>
      <input type="hidden" name="ingredient_ids[]">
      <button type="button" class="rounded-full w-6 h-6 text-amber-700 hover:bg-amber-100 cursor-pointer" data-action="stock-take-picker#remove"></button>`
    chip.querySelector("span").textContent = ingredient.label
    chip.querySelector("input").value = id
    const button = chip.querySelector("button")
    button.textContent = "×"
    button.setAttribute("aria-label", `${this.removeLabelValue} ${ingredient.label}`)

    this.chipsTarget.appendChild(chip)
    this.picked.set(id, chip)
    this.refreshOptions()
  }

  remove(event) {
    const chip = event.target.closest("[data-ingredient-id]")
    if (!chip) return

    this.removeChip(chip.dataset.ingredientId)
    this.refreshOptions()
  }

  removeChip(id) {
    const chip = this.picked.get(id)
    if (chip) chip.remove()
    this.picked.delete(id)
  }

  renderCount() {
    const count = this.picked.size
    this.emptyTarget.classList.toggle("hidden", count > 0)
    this.countTarget.textContent = count > 0 ? this.countTarget.dataset.template.replace("%{count}", count) : ""
  }
}
