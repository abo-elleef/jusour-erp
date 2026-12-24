import { Controller } from "@hotwired/stimulus"

const PANEL_AFTER = 60 // seconds nobody has opened the order
const SNOOZE_MS = 60 * 1000
const TYPING_MS = 2000

// The online-order alert (pos/online_order_requests/_alert). Every second: show
// the bar for the first waiting order, and once nobody has opened an order for a
// minute, block the register with its panel. The panel waits while the cashier is
// in the middle of something, and "in a minute" puts it off on this register only.
export default class extends Controller {
  static targets = ["order"]
  static values = { inboxPath: String, refreshUrl: String }

  connect() {
    // Ages come from the server and count on from here: a till's clock may be wrong.
    this.startedAt = Date.now()
    this.typed = () => { this.typedAt = Date.now() }
    this.refresh = () => this.fetchLatest()
    document.addEventListener("keydown", this.typed, true)
    window.addEventListener("live-connection:restored", this.refresh)
    this.timer = setInterval(() => this.tick(), 1000)
    this.tick()
  }

  disconnect() {
    clearInterval(this.timer)
    document.removeEventListener("keydown", this.typed, true)
    window.removeEventListener("live-connection:restored", this.refresh)
  }

  tick() {
    const elapsed = Math.floor((Date.now() - this.startedAt) / 1000)
    const waiting = this.waitingOrders(elapsed)

    this.orderTargets.forEach((order) => {
      const age = Number(order.dataset.age) + elapsed
      order.querySelectorAll("[data-timer]").forEach((el) => { el.textContent = this.clock(age) })
      order.querySelector("[data-bar]").hidden = order !== waiting[0]
      if (!waiting.includes(order)) order.querySelector("dialog[open]")?.close()
    })
    if (waiting.length === 0) return

    this.element.querySelectorAll("[data-more]").forEach((more) => {
      more.hidden = waiting.length === 1
      more.firstElementChild.textContent = `+${waiting.length - 1}`
    })

    this.openPanel(waiting.find((order) => this.needsPanel(order, elapsed)))
  }

  // Not the one already on screen, nor any on the inbox page, which lists them all.
  waitingOrders(elapsed) {
    const here = window.location.pathname
    if (here === this.inboxPathValue) return []
    return this.orderTargets.filter((order) => {
      const expiresIn = order.dataset.expiresIn
      return order.dataset.path !== here && (expiresIn === "" || Number(expiresIn) > elapsed)
    })
  }

  needsPanel(order, elapsed) {
    return order.dataset.opened !== "true" &&
      Number(order.dataset.age) + elapsed >= PANEL_AFTER &&
      Date.now() >= this.snoozedUntil(order.dataset.token)
  }

  openPanel(order) {
    if (!order || this.element.querySelector("dialog[open]") || this.busy()) return
    const dialog = order.querySelector("dialog")
    dialog.showModal()
    // showModal focuses the first link; an Enter meant for the register would open it.
    dialog.focus()
  }

  // Paying, choosing an item's options, any other popup, answering another online
  // order, counting the drawer, or typing.
  busy() {
    const payment = document.getElementById("payment-modal")
    return Boolean(
      document.querySelector("dialog[open], #modifier_modal form, [data-pos-busy]") ||
      (payment && !payment.classList.contains("hidden")) ||
      Date.now() - (this.typedAt || 0) < TYPING_MS
    )
  }

  // Puts off every order waiting now, or the next one's panel would open at once.
  later() {
    const until = Date.now() + SNOOZE_MS
    this.snoozes = { ...this.snoozes }
    this.orderTargets.forEach(({ dataset: { token } }) => {
      this.snoozes[token] = until
      try { window.sessionStorage.setItem(this.snoozeKey(token), String(until)) } catch (_e) { /* no storage */ }
    })
    this.element.querySelector("dialog[open]")?.close()
  }

  snoozedUntil(token) {
    let stored = 0
    try { stored = Number(window.sessionStorage.getItem(this.snoozeKey(token)) || 0) } catch (_e) { /* no storage */ }
    return Math.max(stored, this.snoozes?.[token] || 0)
  }

  snoozeKey(token) { return `online-alert-later:${token}` }

  async fetchLatest() {
    try {
      const response = await fetch(this.refreshUrlValue, { headers: { Accept: "text/vnd.turbo-stream.html" } })
      if (response.ok) window.Turbo.renderStreamMessage(await response.text())
    } catch (_e) { /* still offline; the next reconnect tries again */ }
  }

  clock(seconds) {
    return `${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, "0")}`
  }
}
