import { Controller } from "@hotwired/stimulus"

// "Copy from description" on the menu item form: fills the kitchen details
// field from the customer description, squashed to one line, so an offer's
// contents need not be typed twice. The user then trims it for the kitchen.
export default class extends Controller {
  static targets = ["source", "destination"]

  copy(event) {
    event.preventDefault()
    const text = this.sourceTarget.value.replace(/\s+/g, " ").trim()
    if (!text) return

    const max = this.destinationTarget.maxLength
    this.destinationTarget.value = max > 0 ? text.slice(0, max) : text
    this.destinationTarget.focus()
  }
}
