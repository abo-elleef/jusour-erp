import { Controller } from "@hotwired/stimulus"

// The POS discount popup (pos/_discount_control). As the cashier types it shows
// what comes off and the new total, and reveals the branch discount PIN when the
// discount goes above the company's limit. The server checks all of it again
// (Discounts::CashierDiscountService); this only saves a refused round trip.
//
// baseCents     what the discount is taken from (items after promos and coupons)
// limit         the company's limit, a percentage ("20", "12.5")
// totalWithout  the order total without this discount
export default class extends Controller {
  static targets = ["type", "value", "unit", "amount", "total", "pinRow", "error", "submit"]
  static values = { baseCents: Number, limit: String, totalWithout: Number }

  connect() {
    this.update()
  }

  update() {
    const percentType = this.type() === "percentage"
    this.unitTarget.textContent = percentType ? "%" : ""

    const value = parseFloat(this.valueTarget.value)
    const base = this.baseCentsValue
    let amount = null
    let percent = null
    let error = null

    if (this.valueTarget.value.trim() !== "" && !(value > 0)) {
      error = this.element.dataset.invalidMessage
    } else if (value > 0) {
      if (percentType) {
        if (value > 100) error = this.element.dataset.percentTooHighMessage
        amount = Math.round((base * value) / 100)
        percent = value
      } else {
        amount = Math.round(value * 100)
        if (amount > base) error = this.element.dataset.amountTooHighMessage
        percent = base > 0 ? (amount * 100) / base : 0
      }
    }

    // Everyone, owners and managers included, needs the PIN above the limit.
    const needsPin = percent !== null && !error && percent > parseFloat(this.limitValue || "0") + 1e-9
    this.pinRowTarget.classList.toggle("hidden", !needsPin)
    const pinInput = this.pinRowTarget.querySelector("input:not([type=hidden])")
    if (pinInput) pinInput.required = needsPin

    this.errorTarget.textContent = error || ""
    this.errorTarget.classList.toggle("hidden", !error)
    this.submitTarget.disabled = Boolean(error) || amount === null

    if (amount === null || error) {
      this.amountTarget.textContent = "—"
      this.totalTarget.textContent = "—"
      return
    }
    const shown = percentType ? `${this.money(amount)} (${+value.toFixed(2)}%)` : `${this.money(amount)} (${+percent.toFixed(1)}%)`
    this.amountTarget.textContent = `-${shown}`
    this.totalTarget.textContent = this.money(Math.max(this.totalWithoutValue - amount, 0))
  }

  type() {
    return this.typeTargets.find((input) => input.checked)?.value || "percentage"
  }

  money(cents) {
    return (cents / 100).toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 })
  }
}
