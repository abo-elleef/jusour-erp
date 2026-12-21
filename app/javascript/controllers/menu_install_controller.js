import { Controller } from "@hotwired/stimulus"
import { isIOSSafari, isPhone, isStandalone } from "utils/installed_app"

// Offers a customer to keep the branch menu on their phone as an app.
//
//   - Android: a button that opens the browser's own install prompt, once the
//     browser has offered it (kept by application.js).
//   - iPhone (Safari): a button that opens the two steps, because Safari lets no
//     page start an install. Shown after a while on the page. An installed
//     iPhone app starts with its own empty storage, so it waits until there is
//     no recent order the customer would lose sight of.
//
// Only while the basket is empty. "Not now" hides it for two months.
//
// Inside the app it also reloads a menu that sat in the background: phones keep
// apps in memory for days and there is no reload button.
const DISMISS_MS = 60 * 24 * 60 * 60 * 1000
const RECENT_ORDER_MS = 24 * 60 * 60 * 1000
const IOS_WAIT_MS = 30 * 1000
const STALE_MS = 30 * 60 * 1000

export default class extends Controller {
  static targets = ["bar", "installButton", "stepsButton", "steps"]
  static values = { storageKey: String, ordersKey: String }

  connect() {
    if (isStandalone()) return this.keepFresh()

    // The basket bar may have been drawn before this controller connected.
    const cartBar = document.querySelector("[data-online-order-target='cartBar']")
    this.basketEmpty = !cartBar || cartBar.classList.contains("hidden")
    if (isIOSSafari()) {
      this.timer = setTimeout(() => { this.waited = true; this.refresh() }, IOS_WAIT_MS)
    }
    this.refresh()
  }

  disconnect() {
    clearTimeout(this.timer)
    if (this.onVisibility) document.removeEventListener("visibilitychange", this.onVisibility)
    if (this.stepsTarget.open) this.stepsTarget.close()
    this.hide() // not in Turbo's saved copy of the page
  }

  cartChanged(event) {
    this.basketEmpty = event.detail.count === 0
    this.refresh()
  }

  refresh() {
    const way = this.way()
    this.installButtonTarget.classList.toggle("hidden", way !== "install")
    this.stepsButtonTarget.classList.toggle("hidden", way !== "steps")
    this.barTarget.classList.toggle("hidden", !way)
  }

  way() {
    if (!isPhone() || isStandalone() || !this.basketEmpty || this.dismissed()) return null
    if (this.prompt()) return "install"
    if (isIOSSafari() && this.waited && !this.hasRecentOrder()) return "steps"
    return null
  }

  // The browser's offer is for the manifest the page had at that moment.
  prompt() {
    const manifest = document.querySelector("link[rel='manifest']")?.href
    return window.jusourInstallManifest === manifest ? window.jusourInstallPrompt : null
  }

  async install() {
    const prompt = this.prompt()
    if (!prompt) return this.hide()
    window.jusourInstallPrompt = null // it works once
    this.hide()
    try {
      prompt.prompt()
      const choice = await prompt.userChoice
      if (choice.outcome === "dismissed") this.remember()
    } catch (_e) {
      // Closed.
    }
  }

  showSteps() {
    this.stepsTarget.showModal()
  }

  dismiss() {
    this.remember()
    this.hide()
  }

  hide() {
    this.barTarget.classList.add("hidden")
  }

  dismissed() {
    const at = Number(this.read(this.storageKeyValue))
    return at > 0 && Date.now() - at < DISMISS_MS
  }

  remember() {
    try {
      window.localStorage.setItem(this.storageKeyValue, String(Date.now()))
    } catch (_e) {
      // Storage blocked: it shows again next time.
    }
  }

  // Saved by recent_orders_controller.js.
  hasRecentOrder() {
    try {
      const orders = JSON.parse(this.read(this.ordersKeyValue) || "[]")
      return orders.some((order) => Date.parse(order.placedAt) > Date.now() - RECENT_ORDER_MS)
    } catch (_e) {
      return false
    }
  }

  read(key) {
    try {
      return window.localStorage.getItem(key)
    } catch (_e) {
      return null
    }
  }

  // ---- inside the app ---------------------------------------------------

  keepFresh() {
    this.onVisibility = () => {
      if (document.hidden) {
        this.hiddenAt = Date.now()
      } else if (this.hiddenAt && Date.now() - this.hiddenAt > STALE_MS && !document.querySelector("dialog[open]")) {
        window.location.reload() // the basket is saved on the phone
      }
    }
    document.addEventListener("visibilitychange", this.onVisibility)
  }
}
