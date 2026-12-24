import { Controller } from "@hotwired/stimulus"

// Counts visits to the public menu: tells the server when the menu is opened and
// when the customer opens an item, fills the basket or reaches the checkout
// (online_order_controller.js dispatches those as "online-order:step").
//
// The branch list page uses it without a url, only to keep where the visitor came
// from: by the time they pick a branch the referrer is our own page.
const SOURCE_KEY = "menu-visit-source"
// Repeating a step says nothing new, but it keeps a long visit alive (the server
// ends a visit after 30 minutes without a word).
const REPEAT_MS = 5 * 60 * 1000

export default class extends Controller {
  static values = { url: String, checkoutUrl: String }

  connect() {
    this.sentAt = {}
    this.source = this.readSource()
    if (!this.hasUrlValue) return
    // A page opened ahead of time or in a background tab is not a visit yet.
    if (document.visibilityState === "visible") return this.send("menu")
    this.onVisible = () => {
      if (document.visibilityState !== "visible") return
      this.stopWaiting()
      this.send("menu")
    }
    document.addEventListener("visibilitychange", this.onVisible)
  }

  disconnect() {
    this.stopWaiting()
  }

  stopWaiting() {
    if (this.onVisible) document.removeEventListener("visibilitychange", this.onVisible)
    this.onVisible = null
  }

  step(event) {
    this.send(event.detail.step)
  }

  // Pickup or delivery, the last field touched and refusals, for the report on why
  // checkouts stop. Field names and codes only, never what was typed. Sent as they
  // happen, not saved up: a request started while the page closes can be lost.
  checkout(event) {
    if (!this.hasCheckoutUrlValue) return
    const body = JSON.stringify(event.detail)
    // Focus and change both report a field; a refusal shown again counts again.
    if (!event.detail.refusal && body === this.lastNote) return
    this.lastNote = body
    this.queue = (this.queue || Promise.resolve()).then(() => this.post(this.checkoutUrlValue, body)).catch(() => {})
  }

  post(url, body) {
    return fetch(url, { method: "POST", keepalive: true, headers: { "Content-Type": "application/json" }, body })
  }

  send(step) {
    const now = Date.now()
    if (!this.hasUrlValue || now - (this.sentAt[step] || 0) < REPEAT_MS) return
    this.sentAt[step] = now
    // One at a time: the first answer sets the visitor cookie the next ones need.
    this.queue = (this.queue || Promise.resolve()).then(() =>
      this.post(this.urlValue, JSON.stringify({ step, ...this.source }))
    ).catch(() => { this.sentAt[step] = 0 })
  }

  // The first page of this tab knows the link tag and the referrer; keep them.
  readSource() {
    const query = new URLSearchParams(window.location.search)
    const tag = query.get("src") || query.get("utm_source")
    let outside = null
    try {
      if (document.referrer && new URL(document.referrer).host !== window.location.host) outside = document.referrer
    } catch { /* an odd referrer is no referrer */ }

    try {
      const saved = JSON.parse(window.sessionStorage.getItem(SOURCE_KEY) || "null")
      if (!tag && saved) return saved
      const source = { tag, referrer: outside }
      window.sessionStorage.setItem(SOURCE_KEY, JSON.stringify(source))
      return source
    } catch {
      return { tag, referrer: outside }
    }
  }
}
