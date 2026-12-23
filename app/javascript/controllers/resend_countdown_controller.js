import { Controller } from "@hotwired/stimulus"

// The "Resend code" button on the public-menu sign-in code screen: disabled
// and counting down until the server would send another code
// (CustomerSignIn::RequestCode::RESEND_AFTER), then it can be pressed.
export default class extends Controller {
  static values = { seconds: Number, label: String, waiting: String }

  connect() {
    this.left = this.secondsValue
    this.tick()
    if (this.left > 0) this.timer = setInterval(() => this.tick(), 1000)
  }

  disconnect() {
    clearInterval(this.timer)
  }

  tick() {
    if (this.left > 0) {
      this.element.disabled = true
      this.element.textContent = this.waitingValue.replace("%{seconds}", this.left)
      this.left -= 1
    } else {
      clearInterval(this.timer)
      this.element.disabled = false
      this.element.textContent = this.labelValue
    }
  }
}
