import { Controller } from "@hotwired/stimulus"

// Ingredient form: the expense account field only matters for a service item,
// and the stock fields only for goods.
export default class extends Controller {
  static targets = ["select", "service", "stock"]

  connect() { this.sync() }

  sync() {
    const service = this.selectTarget.value === "service"
    this.serviceTargets.forEach((el) => { el.hidden = !service })
    this.stockTargets.forEach((el) => { el.hidden = service })
  }
}
