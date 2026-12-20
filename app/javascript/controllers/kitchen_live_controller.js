import { Controller } from "@hotwired/stimulus"

const EVERY_MS = 60000
const RETRY_MS = 2000

// New orders are pushed to this screen as they happen. This covers what a push
// cannot: anything sent while the tablet slept or the internet was down. It asks
// when the screen wakes or reconnects, and once a minute besides.
export default class extends Controller {
  static values = { version: String }

  connect() {
    this.check = this.check.bind(this)
    this.onVisible = () => { if (!document.hidden) this.check() }
    this.onSubmitStart = () => { this.saving = true }
    this.onSubmitEnd = () => { this.saving = false }

    this.timer = setInterval(this.check, EVERY_MS)
    window.addEventListener("online", this.check)
    document.addEventListener("visibilitychange", this.onVisible)
    document.addEventListener("turbo:submit-start", this.onSubmitStart)
    document.addEventListener("turbo:submit-end", this.onSubmitEnd)

    // Turbo marks its live connection on this element; it coming back means there
    // may be updates nobody delivered.
    const source = document.querySelector("turbo-cable-stream-source")
    this.observer = new MutationObserver(() => { if (source.hasAttribute("connected")) this.check() })
    if (source) this.observer.observe(source, { attributeFilter: ["connected"] })
  }

  disconnect() {
    this.gone = true
    clearInterval(this.timer)
    clearTimeout(this.retry)
    this.observer.disconnect()
    window.removeEventListener("online", this.check)
    document.removeEventListener("visibilitychange", this.onVisible)
    document.removeEventListener("turbo:submit-start", this.onSubmitStart)
    document.removeEventListener("turbo:submit-end", this.onSubmitEnd)
  }

  // Asks first and redraws only for a change. Redrawing blindly would flash the
  // screen every minute, and with no internet would leave a browser error page.
  async check() {
    if (this.checking) return

    this.checking = true
    try {
      const response = await fetch(window.location.href, {
        headers: { Accept: "text/html" }, cache: "no-store", signal: AbortSignal.timeout(15000)
      })
      if (!response.ok) return

      const page = new DOMParser().parseFromString(await response.text(), "text/html")
      const fresh = page.querySelector("[data-kitchen-live-version-value]")
      // No kitchen in the answer: signed out, so let the sign-in page show.
      if (fresh?.dataset.kitchenLiveVersionValue !== this.versionValue) this.redraw()
    } catch {
      // Still offline: the next check tries again.
    } finally {
      this.checking = false
    }
  }

  // Never in the middle of a press or its celebration.
  redraw() {
    if (this.gone) return
    if (this.saving || document.querySelector("[data-celebrating]")) {
      clearTimeout(this.retry)
      this.retry = setTimeout(this.check, RETRY_MS)
      return
    }
    window.Turbo.visit(window.location.href, { action: "replace" })
  }
}
