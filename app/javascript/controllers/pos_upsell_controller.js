import { Controller } from "@hotwired/stimulus"
import { upsellSuggestions } from "utils/upsell"
import { posCartHeaders, rememberPosCart } from "utils/pos_cart"
import { showToast } from "utils/toast"

// The upsell popup (pos/_upsell_dialog). It sits in front of Place (F8) and
// Charge (F9): a click on either — by mouse or by the F-key, which clicks the
// button — is caught here first. When the cart is a draft not offered yet and an
// upsell rule matches it, the popup opens instead; otherwise the click goes
// through untouched, so a cart with nothing to suggest is exactly as fast as
// before.
//
// Keys 1-4 tick a suggestion on or off. Enter or Esc:
//   - nothing ticked: the customer said no, so Place or Charge goes ahead (the
//     same button is clicked again);
//   - something ticked: it is added (one request, which also records what was
//     shown and taken) and the cashier is back on the cart, with the new total
//     to tell the customer. Place or Charge is pressed again from there, and
//     the popup doesn't come back for this order.
// Enter never adds anything by itself.
const TICKED = ["border-emerald-400", "bg-emerald-50"]

export default class extends Controller {
  static targets = ["rules", "list", "row", "continue", "continueLabel"]
  // max and shortcuts come from the upsell settings (UpsellSettings).
  static values = { url: String, max: { type: Number, default: 4 }, shortcuts: { type: Array, default: ["place-order", "charge"] } }

  connect() {
    try {
      this.rules = JSON.parse(this.rulesTarget.textContent || "[]")
    } catch (_err) {
      this.rules = []
    }
    // Orders already offered on this page, in case the cart frame hasn't
    // caught up with the server yet.
    this.offered = new Set()
    this.intercept = this.intercept.bind(this)
    document.addEventListener("click", this.intercept, true)
  }

  disconnect() {
    document.removeEventListener("click", this.intercept, true)
  }

  intercept(event) {
    if (this.passing || this.rules.length === 0) return
    const button = event.target instanceof Element && event.target.closest("[data-pos-shortcut]")
    if (!button || !this.shortcutsValue.includes(button.dataset.posShortcut) || button.disabled) return

    const cart = this.cartState()
    if (!cart?.offerable || !cart.order_id || this.offered.has(cart.order_id)) return
    const suggestions = upsellSuggestions(this.rules, cart.lines, this.maxValue)
    if (suggestions.length === 0) return

    event.preventDefault()
    event.stopImmediatePropagation()
    this.open(button.dataset.posShortcut, cart.order_id, suggestions)
  }

  open(action, orderId, suggestions) {
    this.action = action
    this.orderId = orderId
    this.suggestions = suggestions
    this.ticked = new Set()
    this.busy = false
    this.updateContinueLabel()

    this.listTarget.replaceChildren(...suggestions.map((rule, index) => {
      const row = this.rowTarget.content.firstElementChild.cloneNode(true)
      const button = row.querySelector("button")
      button.dataset.index = index
      button.dataset.testid = "pos-upsell-option"
      button.setAttribute("aria-pressed", "false")
      row.querySelector("[data-slot='key']").textContent = index + 1
      row.querySelector("[data-slot='label']").textContent = rule.label
      row.querySelector("[data-slot='price']").textContent = rule.price_text || ""
      return row
    }))
    if (!this.element.open) this.element.showModal()
    this.continueTarget.focus()
  }

  toggle(event) {
    this.flip(Number(event.currentTarget.dataset.index))
  }

  flip(index) {
    const rule = this.suggestions?.[index]
    if (!rule || this.busy) return
    this.ticked.has(rule.id) ? this.ticked.delete(rule.id) : this.ticked.add(rule.id)

    const button = this.listTarget.querySelector(`button[data-index="${index}"]`)
    const on = this.ticked.has(rule.id)
    button.setAttribute("aria-pressed", String(on))
    button.classList.toggle(TICKED[0], on)
    button.classList.toggle(TICKED[1], on)
    button.querySelector("[data-slot='tick']").textContent = on ? "✓" : ""
    this.updateContinueLabel()
  }

  // "Continue" with nothing ticked, "Add to order" once something is.
  updateContinueLabel() {
    const { continueText, addText } = this.continueLabelTarget.dataset
    this.continueLabelTarget.textContent = this.ticked.size > 0 ? addText : continueText
  }

  keydown(event) {
    if (event.key === "Enter") {
      event.preventDefault()
      return this.proceed()
    }
    const digit = this.digit(event)
    if (digit !== null && digit >= 1 && digit <= this.suggestions.length) {
      event.preventDefault()
      this.flip(digit - 1)
    }
  }

  // Esc: same as Enter (carry on), never a dead end.
  cancel(event) {
    event.preventDefault()
    this.proceed()
  }

  async proceed() {
    if (this.busy) return
    this.busy = true
    const accepted = [...this.ticked]
    const body = JSON.stringify({
      order_id: this.orderId,
      shown: this.suggestions.map((rule) => rule.id),
      accepted
    })
    this.offered.add(this.orderId)
    this.element.close()

    if (accepted.length === 0) {
      // Nothing to add: record what was shown without holding the cashier up.
      // keepalive lets it finish even if Place navigates away first.
      fetch(this.urlValue, { method: "POST", headers: this.headers(), body, keepalive: true, credentials: "same-origin" })
        .catch(() => {})
      return this.resume()
    }

    const before = document.getElementById("pos-upsell-cart")
    try {
      const resp = await fetch(this.urlValue, { method: "POST", headers: this.headers(), body, credentials: "same-origin" })
      rememberPosCart(resp)
      if ((resp.headers.get("content-type") || "").includes("turbo-stream")) {
        window.Turbo.renderStreamMessage(await resp.text())
      }
      if (!resp.ok) throw new Error(String(resp.status))
      await this.cartReplaced(before)
    } catch (_err) {
      showToast(this.element.dataset.failedMessage || "", { type: "alert" })
    }
    // Back on the cart with the new total. The cashier presses Place or Charge
    // again (no popup this time); the added line is highlighted by the cart.
    this.busy = false
  }

  // Click Place or Charge again (the re-rendered button, with the new total).
  resume() {
    this.busy = false
    const button = document.querySelector(`[data-pos-shortcut="${this.action}"]`)
    if (!button || button.disabled) return
    this.passing = true
    try {
      button.click()
    } finally {
      this.passing = false
    }
  }

  // Turbo applies a stream a tick after it is handed over; wait until the cart
  // frame is the new one (timers, not animation frames: those stall in a
  // background tab).
  cartReplaced(before) {
    return new Promise((resolve) => {
      const started = Date.now()
      const check = () => {
        const now = document.getElementById("pos-upsell-cart")
        if ((now && now !== before) || Date.now() - started > 2000) return resolve()
        setTimeout(check, 20)
      }
      check()
    })
  }

  cartState() {
    try {
      return JSON.parse(document.getElementById("pos-upsell-cart")?.textContent || "null")
    } catch (_err) {
      return null
    }
  }

  headers() {
    return {
      "Content-Type": "application/json",
      Accept: "text/vnd.turbo-stream.html",
      "X-CSRF-Token": document.querySelector("meta[name='csrf-token']")?.content ?? "",
      ...posCartHeaders()
    }
  }

  digit(event) {
    const byCode = event.code?.match(/^(?:Digit|Numpad)(\d)$/)
    if (byCode) return Number(byCode[1])
    const latin = "0123456789".indexOf(event.key)
    if (latin >= 0 && event.key.length === 1) return latin
    const arabic = "٠١٢٣٤٥٦٧٨٩".indexOf(event.key)
    return arabic >= 0 && event.key.length === 1 ? arabic : null
  }
}
