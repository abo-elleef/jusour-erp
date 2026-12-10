import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  submit() {
    this.element.requestSubmit()
  }

  // For a whole filter form (change->auto-submit#submitOnChange): any field
  // that changes reloads the list, so there's no Apply button. A searchable
  // select's typing box is skipped: its pick (or clearing it) changes the
  // hidden field, which submits instead.
  submitOnChange(event) {
    if (event.target.matches("[data-searchable-select-target='input']")) return
    this.submit()
  }

  // For a search box with no button: once it's emptied (text deleted or the
  // box's own × pressed), reload so the full list comes back.
  submitIfCleared(event) {
    if (event.target.value === "") this.submit()
  }
}
