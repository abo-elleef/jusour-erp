import { Controller } from "@hotwired/stimulus"

// A saved value list picked from a select fills the values box (one per line),
// added after whatever is typed there already.
export default class extends Controller {
  static targets = ["values"]

  fill(event) {
    const picked = event.target.value
    if (!picked) return
    const current = this.valuesTarget.value.trim()
    this.valuesTarget.value = current ? `${current}\n${picked}` : picked
    event.target.value = ""
  }
}
