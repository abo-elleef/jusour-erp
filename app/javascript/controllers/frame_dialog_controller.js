import { Controller } from "@hotwired/stimulus"

// A <dialog> around a Turbo Frame: links that target the frame open it, and it
// closes after a form inside saves. Closing empties the frame, so the next
// link never flashes the previous content.
export default class extends Controller {
  static targets = ["frame"]

  open() {
    if (!this.element.open) this.element.showModal()
  }

  close() {
    this.element.close()
  }

  submitted(event) {
    if (event.detail.success) this.close()
  }

  backdropClose(event) {
    if (event.target === this.element) this.close()
  }

  clear() {
    this.frameTarget.removeAttribute("src")
    this.frameTarget.replaceChildren()
  }
}
