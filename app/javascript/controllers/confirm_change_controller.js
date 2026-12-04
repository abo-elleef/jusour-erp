import { Controller } from "@hotwired/stimulus"

// Asks before a form is sent when any of its marked checkboxes moved from how
// the page drew them — "this starts the customised recipes over". With no
// message (nothing to lose) the form just goes.
export default class extends Controller {
  static targets = ["field"]
  static values = { message: String }

  check(event) {
    if (!this.messageValue) return
    const changed = this.fieldTargets.some((field) => field.checked !== field.defaultChecked)
    if (changed && !window.confirm(this.messageValue)) event.preventDefault()
  }
}
