import { Controller } from "@hotwired/stimulus"

// Shows the shipping-company picker only for a delivery, and the online
// payment-method picker only when "online" is chosen — both stay in the DOM
// (so their values still submit/validate) but hidden otherwise.
export default class extends Controller {
  static targets = [
    "fulfillmentSelect", "paymentSelect", "shippingCompanyWrap", "onlineMethodWrap",
    "deliveryFeeWrap", "deliveryFeeAmountInput", "onlineMethodSelect", "proofWrap",
    "deliveryAddressWrap",
    // "Available credit: …" under the payment method, for "from customer credit".
    "creditLine",
    // "Use customer credit first (500.00)", and the two parts under the total.
    "useCreditWrap", "useCredit", "creditAmount", "splitRow", "splitCredit", "splitRest", "splitMethod",
    // One line shown while the delivery & payment card is folded.
    "summary"
  ]

  connect() {
    this.onCustomerChange = this.onCustomerChange.bind(this)
    window.addEventListener("change", this.onCustomerChange)
    this.applyFulfillment()
    this.applyPaymentMethod()
  }

  disconnect() {
    window.removeEventListener("change", this.onCustomerChange)
  }

  onCustomerChange(event) {
    if (event.target.name === "customer_invoice[customer_id]") this.refreshCredit()
  }

  // Fetches the picked customer's credit: shown when "from customer credit" is
  // chosen, offered as a first part for the methods that can collect the rest.
  async refreshCredit() {
    if (!this.hasCreditLineTarget) return
    const line = this.creditLineTarget
    const customerField = this.element.querySelector("[name='customer_invoice[customer_id]']")
    const customerId = customerField?.value
    const method = this.paymentSelectTarget.value
    const splittable = ["cash", "cash_on_delivery", "online", "split"].includes(method)
    const request = (this.creditRequest = (this.creditRequest || 0) + 1)
    if (method !== "customer_credit") line.hidden = true
    if (!splittable || !customerId) this.offerCredit(0)
    if (!customerId || (method !== "customer_credit" && !splittable)) {
      line.hidden = true
      return
    }
    const url = new URL(line.dataset.url, window.location.origin)
    url.searchParams.set("customer_id", customerId)
    try {
      const response = await fetch(url, { headers: { Accept: "application/json" } })
      if (!response.ok) return
      const data = await response.json()
      // The customer or the method changed while this was loading.
      if (request !== this.creditRequest) return
      if (splittable) return this.offerCredit(data.cents)
      line.textContent = data.label
      line.classList.toggle("text-emerald-700", data.cents > 0)
      line.classList.toggle("text-red-700", data.cents <= 0)
      line.hidden = false
    } catch (_error) {
      line.hidden = true
    }
  }

  // Hidden and off without credit; a disabled box still submits "0".
  offerCredit(cents) {
    if (!this.hasUseCreditTarget) return
    this.creditCents = cents
    this.useCreditWrapTarget.classList.toggle("hidden", cents <= 0)
    this.useCreditTarget.disabled = cents <= 0
    if (cents <= 0) this.useCreditTarget.checked = false
    this.creditAmountTarget.textContent = this.formatCents(cents)
    this.applyProofRequirement()
  }

  usingCredit() {
    return this.hasUseCreditTarget && this.useCreditTarget.checked && !this.useCreditTarget.disabled && this.creditCents > 0
  }

  totalCents() {
    return Number(this.element.querySelector("[data-customer-invoice-lines-target='totalDisplay']")?.dataset.cents) || 0
  }

  // The whole total comes from the credit, so nothing is collected.
  coveredByCredit() {
    const total = this.totalCents()
    return this.usingCredit() && total > 0 && this.creditCents >= total
  }

  // "From customer credit 500 · Rest to pay 700", under the total.
  refreshSplit() {
    this.applyProofRequirement()
  }

  showSplit() {
    const shown = this.usingCredit()
    // What is left for the payment rows of an invoice paid by several methods.
    const due = Math.max(this.totalCents() - (shown ? this.creditCents : 0), 0)
    this.dispatch("changed", { detail: { method: this.paymentSelectTarget.value, dueCents: due } })
    this.splitRowTargets.forEach((row) => row.classList.toggle("hidden", !shown))
    if (!shown) return
    const total = this.totalCents()
    const credit = Math.min(this.creditCents, Math.max(total, 0))
    this.splitCreditTarget.textContent = `−${this.formatCents(credit)}`
    this.splitRestTarget.textContent = this.formatCents(total - credit)
    const select = this.paymentSelectTarget.value === "online" && this.hasOnlineMethodSelectTarget && this.onlineMethodSelectTarget.value
      ? this.onlineMethodSelectTarget : this.paymentSelectTarget
    this.splitMethodTarget.textContent = total > credit ? `(${select.selectedOptions[0]?.textContent.trim() || ""})` : ""
  }

  formatCents(cents) {
    return (cents / 100).toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 })
  }

  // "Pickup · On account", "Delivery · Online — InstaPay", …
  refreshSummary() {
    if (!this.hasSummaryTarget) return
    const label = (select) => select?.selectedOptions[0]?.textContent.trim() || ""
    let payment = label(this.paymentSelectTarget)
    if (this.paymentSelectTarget.value === "online" && this.hasOnlineMethodSelectTarget && this.onlineMethodSelectTarget.value) {
      payment += ` — ${label(this.onlineMethodSelectTarget)}`
    }
    this.summaryTarget.textContent = [label(this.fulfillmentSelectTarget), payment].filter(Boolean).join(" · ")
  }

  applyFulfillment() {
    const isDelivery = this.fulfillmentSelectTarget.value === "delivery"
    this.shippingCompanyWrapTarget.hidden = !isDelivery
    if (this.hasDeliveryFeeWrapTarget) this.deliveryFeeWrapTarget.hidden = !isDelivery
    if (this.hasDeliveryAddressWrapTarget) this.deliveryAddressWrapTarget.hidden = !isDelivery

    // Pickup never carries a delivery fee (the model zeroes it on save) — clear
    // the visible field too, so the live running total stays accurate while hidden.
    if (!isDelivery && this.hasDeliveryFeeAmountInputTarget) {
      this.deliveryFeeAmountInputTarget.value = ""
      this.deliveryFeeAmountInputTarget.dispatchEvent(new Event("input", { bubbles: true }))
    }
    this.refreshSummary()
  }

  applyPaymentMethod() {
    this.onlineMethodWrapTarget.hidden = this.paymentSelectTarget.value !== "online"
    this.applyProofRequirement()
    this.refreshCredit()
  }

  // The proof image is required (at confirm) only for an online method with
  // requires_proof_image; say so next to the upload field.
  applyProofRequirement() {
    if (!this.hasProofWrapTarget) return
    // Paying from credit moves no outside money, so there is nothing to prove.
    this.proofWrapTarget.hidden = ["customer_credit", "split"].includes(this.paymentSelectTarget.value) || this.coveredByCredit()
    const requiredIds = JSON.parse(this.proofWrapTarget.dataset.proofRequiredIds || "[]")
    const methodId = this.hasOnlineMethodSelectTarget ? this.onlineMethodSelectTarget.value : ""
    const required = !this.coveredByCredit() && this.paymentSelectTarget.value === "online" && requiredIds.includes(methodId)
    this.proofWrapTarget.querySelector("[data-role='proof-required-hint']")?.classList.toggle("hidden", !required)
    this.proofWrapTarget.querySelector("[data-role='proof-optional-hint']")?.classList.toggle("hidden", required)
    this.showSplit()
    this.refreshSummary()
  }
}
