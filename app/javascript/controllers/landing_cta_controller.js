import { Controller } from "@hotwired/stimulus"

// Shows the phone's bottom WhatsApp bar only while none of the page's own
// WhatsApp buttons (hero, closing section) is on screen.
export default class extends Controller {
  static targets = ["button", "bar"]

  connect() {
    if (!this.hasBarTarget) return

    this.visible = new Set()
    this.observer = new IntersectionObserver((entries) => {
      entries.forEach(({ target, isIntersecting }) => {
        isIntersecting ? this.visible.add(target) : this.visible.delete(target)
      })
      this.barTarget.hidden = this.visible.size > 0
    })
    this.buttonTargets.forEach((button) => this.observer.observe(button))
  }

  disconnect() {
    this.observer?.disconnect()
  }
}
