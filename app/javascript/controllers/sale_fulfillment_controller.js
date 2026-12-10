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

  // Fetches the picked customer's credit when "from customer credit" is chosen.
  async refreshCredit() {
    if (!this.hasCreditLineTarget) return
    const line = this.creditLineTarget
    const customerField = this.element.querySelector("[name='customer_invoice[customer_id]']")
    const customerId = customerField?.value
    if (this.paymentSelectTarget.value !== "customer_credit" || !customerId) {
      line.hidden = true
      return
    }
    const url = new URL(line.dataset.url, window.location.origin)
    url.searchParams.set("customer_id", customerId)
    try {
      const response = await fetch(url, { headers: { Accept: "application/json" } })
      if (!response.ok) return
      const data = await response.json()
      line.textContent = data.label
      line.classList.toggle("text-emerald-700", data.cents > 0)
      line.classList.toggle("text-red-700", data.cents <= 0)
      line.hidden = false
    } catch (_error) {
      line.hidden = true
    }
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
    this.proofWrapTarget.hidden = this.paymentSelectTarget.value === "customer_credit"
    const requiredIds = JSON.parse(this.proofWrapTarget.dataset.proofRequiredIds || "[]")
    const methodId = this.hasOnlineMethodSelectTarget ? this.onlineMethodSelectTarget.value : ""
    const required = this.paymentSelectTarget.value === "online" && requiredIds.includes(methodId)
    this.proofWrapTarget.querySelector("[data-role='proof-required-hint']")?.classList.toggle("hidden", !required)
    this.proofWrapTarget.querySelector("[data-role='proof-optional-hint']")?.classList.toggle("hidden", required)
    this.refreshSummary()
  }
}
