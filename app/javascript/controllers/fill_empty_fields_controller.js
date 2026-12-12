import { Controller } from "@hotwired/stimulus"

// Two fields that usually hold the same number (the invoice form's standard
// delivery fee and the fee charged to the customer): typing in one fills the
// other while it is empty or 0. A field the user has typed in (a 0 for free
// delivery included) is never changed; one this controller filled keeps
// following until the user types over it.
export default class extends Controller {
  static targets = ["field"]

  fill(event) {
    if (this.filling) return
    const source = event.target
    delete source.dataset.autofilled
    // Only a real keystroke counts as typing: the fulfillment switch clears the
    // fee with a synthetic input event, which must not lock the field.
    if (event.isTrusted) source.dataset.typed = "true"

    this.filling = true
    try {
      this.fieldTargets.forEach((field) => {
        if (field === source || field.dataset.typed === "true") return
        if (!this.isEmpty(field.value) && field.dataset.autofilled !== "true") return

        field.value = source.value
        field.dataset.autofilled = "true"
        // Totals and other listeners on that field see the new number.
        field.dispatchEvent(new Event("input", { bubbles: true }))
      })
    } finally {
      this.filling = false
    }
  }

  isEmpty(value) {
    const text = String(value || "").trim()
    return text === "" || Number(text) === 0
  }
}
