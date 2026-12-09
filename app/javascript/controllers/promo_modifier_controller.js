import { Controller } from "@hotwired/stimulus"

// Promo form: the "only with this choice" select lists the choices of the
// menu item picked above it, and hides when that item has no choices. Also used
// by the upsell rule form (item-field value names its menu item field).
export default class extends Controller {
  static targets = ["select", "wrapper"]
  static values = { choices: Object, anyLabel: String, itemField: { type: String, default: "menu_promo[menu_item_id]" } }

  connect() {
    this.refresh()
  }

  refresh() {
    const itemId = this.element.querySelector(`[name='${this.itemFieldValue}']`)?.value
    const choices = this.choicesValue[itemId] || []
    const current = this.selectTarget.value

    this.selectTarget.replaceChildren(new Option(this.anyLabelValue, ""))
    choices.forEach(({ id, label }) => {
      this.selectTarget.add(new Option(label, id, false, id === current))
    })
    if (!choices.some(({ id }) => id === current)) this.selectTarget.value = ""

    this.wrapperTarget.hidden = choices.length === 0
  }
}
