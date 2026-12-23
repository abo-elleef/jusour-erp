import { Controller } from "@hotwired/stimulus"

// Keeps a customer's order page current. It asks for a short version string and
// reloads only when that changed, so the animation and the customer's place on
// the page are left alone in between. Paused while the page is hidden, and asks
// at once when the customer comes back to it.
export default class extends Controller {
  static values = { url: String, version: String, interval: { type: Number, default: 20000 } }

  connect() {
    this.check = this.check.bind(this)
    this.timer = setInterval(this.check, this.intervalValue)
    document.addEventListener("visibilitychange", this.check)
    window.addEventListener("online", this.check)
  }

  disconnect() {
    this.gone = true
    clearInterval(this.timer)
    document.removeEventListener("visibilitychange", this.check)
    window.removeEventListener("online", this.check)
  }

  async check() {
    if (document.hidden || this.checking) return

    this.checking = true
    try {
      const response = await fetch(this.urlValue, {
        headers: { Accept: "application/json" }, cache: "no-store", signal: AbortSignal.timeout(15000)
      })
      if (!response.ok) return

      const { version } = await response.json()
      if (version !== this.versionValue && !this.gone) window.Turbo.visit(window.location.href, { action: "replace" })
    } catch {
      // No internet: the next check tries again.
    } finally {
      this.checking = false
    }
  }
}
