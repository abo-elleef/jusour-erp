import { Controller } from "@hotwired/stimulus"
import { readBasket, writeBasket, toLatinDigits } from "controllers/storefront_basket_controller"

// The storefront basket page (public/storefront_orders#new). Lines and totals
// always come from the server (#requote → storefront_orders#quote); the browser
// only remembers listing ids and quantities. The form shows only the choices
// that fit: delivery when the branch has delivery areas, cash at the branch for
// pickup, cash on delivery for delivery, and the proof upload when the chosen
// transfer method asks for one.
export default class extends Controller {
  static targets = [
    "lines", "empty", "checkout", "subtotal", "fee", "feeBefore", "feeRow", "total",
    "form", "deliveryOption", "deliveryFields", "area", "address",
    "paymentOption", "methodDetails", "proof", "error", "submit", "recent",
    "emailOptional", "emailRequired"
  ]
  static values = { key: String, recentKey: String, quoteUrl: String, ordersUrl: String, i18n: Object }

  connect() {
    this.onChanged = () => this.requote()
    window.addEventListener("storefront-basket:changed", this.onChanged)
    this.locationChanged()
    this.renderRecent()
  }

  disconnect() {
    window.removeEventListener("storefront-basket:changed", this.onChanged)
  }

  // ---- basket lines -------------------------------------------------------

  async requote() {
    const items = readBasket(this.keyValue)
    this.emptyTarget.classList.toggle("hidden", items.length > 0)
    this.checkoutTarget.classList.toggle("hidden", items.length === 0)
    if (items.length === 0) return

    const response = await this.post(this.quoteUrlValue, JSON.stringify({ items, ...this.placeParams() }), "application/json")
    if (!response.ok) return
    const data = await response.json()

    if (data.unavailable.length > 0) {
      writeBasket(this.keyValue, items.filter((i) => !data.unavailable.includes(i.listing_id)))
      this.showError(this.i18nValue.unavailable)
      return
    }
    this.renderLines(data)
  }

  renderLines(data) {
    this.linesTarget.innerHTML = data.lines.map((line) => `
      <li class="flex items-center gap-3 py-3" data-listing-id="${esc(line.listing_id)}">
        <div class="min-w-0 flex-1">
          <p class="font-medium text-stone-900 leading-snug" dir="auto">${esc(line.name)}</p>
          ${bundleItems(line)}
          <p class="text-xs text-stone-500 tabular-nums">${esc(line.unit_price)}${line.unit_label ? " / " + esc(line.unit_label) : ""}</p>
        </div>
        <div class="flex items-center rounded-full border border-stone-300">
          <button type="button" class="px-3 py-1 text-lg leading-none" data-action="storefront-checkout#decrement" aria-label="${esc(this.i18nValue.less)}">−</button>
          <input type="text" inputmode="numeric" value="${line.quantity}" aria-label="${esc(this.i18nValue.quantity)}"
                 class="w-12 border-0 bg-transparent p-0 text-center text-sm tabular-nums focus:ring-0"
                 data-action="change->storefront-checkout#setQuantity">
          <button type="button" class="px-3 py-1 text-lg leading-none" data-action="storefront-checkout#increment" aria-label="${esc(this.i18nValue.more)}">+</button>
        </div>
        <p class="w-24 text-end text-sm font-semibold tabular-nums">${esc(line.line_total)}</p>
        <button type="button" class="text-xs text-stone-500 hover:text-red-700" data-action="storefront-checkout#remove">${esc(this.i18nValue.remove)}</button>
      </li>`).join("")
    this.subtotalTarget.textContent = data.subtotal
    this.feeTarget.textContent = data.delivery_fee
    this.feeBeforeTarget.textContent = data.delivery_fee_before || ""
    this.feeBeforeTarget.classList.toggle("hidden", !data.delivery_fee_before)
    this.feeRowTarget.classList.toggle("hidden", !this.isDelivery())
    this.totalTarget.textContent = data.total
  }

  increment(event) { this.changeQuantity(event, (q) => q + 1) }
  decrement(event) { this.changeQuantity(event, (q) => q - 1) }

  setQuantity(event) {
    const value = parseInt(toLatinDigits(event.currentTarget.value), 10)
    this.changeQuantity(event, () => (Number.isInteger(value) ? value : 1))
  }

  remove(event) { this.changeQuantity(event, () => 0) }

  changeQuantity(event, fn) {
    const id = event.currentTarget.closest("[data-listing-id]").dataset.listingId
    const items = readBasket(this.keyValue)
      .map((item) => (item.listing_id === id ? { ...item, quantity: Math.min(9999, fn(item.quantity)) } : item))
      .filter((item) => item.quantity > 0)
    writeBasket(this.keyValue, items) // fires storefront-basket:changed → requote
  }

  // ---- branch, delivery, payment ------------------------------------------

  locationChanged() {
    const locationId = this.selectedValue("location_id")
    let areaCount = 0
    this.areaTarget.querySelectorAll("option[data-location-id]").forEach((option) => {
      const show = option.dataset.locationId === locationId
      option.hidden = !show
      option.disabled = !show
      if (show) areaCount += 1
    })
    if (this.areaTarget.selectedOptions[0]?.disabled) this.areaTarget.value = ""
    this.deliveryOptionTarget.classList.toggle("hidden", areaCount === 0)
    if (areaCount === 0) this.pick("fulfillment", "pickup")
    this.fulfillmentChanged()
  }

  fulfillmentChanged() {
    const delivery = this.isDelivery()
    this.deliveryFieldsTarget.classList.toggle("hidden", !delivery)
    this.areaTarget.required = delivery
    this.addressTarget.required = delivery
    this.paymentOptionTargets.forEach((option) => {
      const fits = !option.dataset.for || option.dataset.for === (delivery ? "delivery" : "pickup")
      option.classList.toggle("hidden", !fits)
      const radio = option.querySelector("input[type=radio]")
      radio.disabled = !fits
      if (!fits && radio.checked) radio.checked = false
    })
    this.paymentChanged()
    this.requote()
  }

  paymentChanged() {
    const value = this.selectedValue("payment_option")
    this.methodDetailsTargets.forEach((el) => el.classList.toggle("hidden", el.dataset.option !== value))
    const option = this.paymentOptionTargets.find((el) => el.querySelector("input")?.value === value)
    const needsProof = option?.dataset.requiresProof === "true"
    this.proofTarget.classList.toggle("hidden", !needsProof)
    this.proofTarget.querySelector("input[type=file]").required = needsProof
    // Paymob needs an email for a card payment.
    const needsEmail = option?.dataset.requiresEmail === "true"
    const email = this.formTarget.querySelector("input[name=email]")
    if (email) email.required = needsEmail
    if (this.hasEmailOptionalTarget) this.emailOptionalTarget.classList.toggle("hidden", needsEmail)
    if (this.hasEmailRequiredTarget) this.emailRequiredTarget.classList.toggle("hidden", !needsEmail)
  }

  // ---- send ---------------------------------------------------------------

  async submit(event) {
    event.preventDefault()
    this.hideError()
    if (!this.formTarget.reportValidity()) return

    const items = readBasket(this.keyValue)
    const data = new FormData(this.formTarget)
    const option = String(data.get("payment_option") || "")
    data.delete("payment_option")
    if (option.startsWith("method:")) {
      data.set("payment_choice", "method")
      data.set("sales_payment_method_id", option.slice("method:".length))
    } else {
      data.set("payment_choice", option)
    }
    items.forEach((item) => {
      data.append("items[][listing_id]", item.listing_id)
      data.append("items[][quantity]", item.quantity)
    })

    this.submitTarget.disabled = true
    try {
      const response = await this.post(this.ordersUrlValue, data)
      const body = await response.json().catch(() => ({}))
      if (response.ok) {
        writeBasket(this.keyValue, [])
        this.rememberOrder(body.token, body.tracking_url || body.url)
        window.location.href = body.url
        return
      }
      this.showError(body.message || this.i18nValue.failed)
    } catch (_e) {
      this.showError(this.i18nValue.failed)
    }
    this.submitTarget.disabled = false
  }

  // ---- helpers --------------------------------------------------------------

  placeParams() {
    return {
      location_id: this.selectedValue("location_id"),
      fulfillment: this.selectedValue("fulfillment"),
      delivery_area_id: this.areaTarget.value
    }
  }

  isDelivery() { return this.selectedValue("fulfillment") === "delivery" }

  selectedValue(name) {
    const field = this.formTarget.elements[name]
    if (!field) return ""
    if (field instanceof RadioNodeList) return field.value
    return field.value
  }

  pick(name, value) {
    const radio = this.formTarget.querySelector(`input[name="${name}"][value="${value}"]`)
    if (radio) radio.checked = true
  }

  rememberOrder(token, url) {
    try {
      const recent = JSON.parse(localStorage.getItem(this.recentKeyValue) || "[]")
      const next = [{ token, url, at: Date.now() }, ...recent.filter((o) => o.token !== token)].slice(0, 5)
      localStorage.setItem(this.recentKeyValue, JSON.stringify(next))
    } catch (_e) { /* not remembered */ }
  }

  renderRecent() {
    if (!this.hasRecentTarget) return
    let recent = []
    try { recent = JSON.parse(localStorage.getItem(this.recentKeyValue) || "[]") } catch (_e) { recent = [] }
    const monthAgo = Date.now() - 30 * 24 * 3600 * 1000
    recent = recent.filter((o) => o && o.url && o.at > monthAgo)
    if (recent.length === 0) return
    this.recentTarget.classList.remove("hidden")
    this.recentTarget.querySelector("ul").innerHTML = recent.map((o) =>
      `<li><a class="text-(--sf-primary) hover:underline" href="${esc(o.url)}">${esc(new Date(o.at).toLocaleString())}</a></li>`).join("")
  }

  showError(message) {
    this.errorTarget.textContent = message
    this.errorTarget.classList.remove("hidden")
    this.errorTarget.scrollIntoView({ behavior: "smooth", block: "center" })
  }

  hideError() { this.errorTarget.classList.add("hidden") }

  post(url, body, contentType) {
    const headers = { Accept: "application/json", "X-CSRF-Token": document.querySelector("meta[name=csrf-token]")?.content }
    if (contentType) headers["Content-Type"] = contentType
    return fetch(url, { method: "POST", headers, body, credentials: "same-origin" })
  }
}

function esc(value) {
  return String(value ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c])
}

// A bundle line's products, one per line (older quotes only have "contents").
function bundleItems(line) {
  const items = line.items
    ? line.items.map((item) => `${item.quantity} × ${item.name}`)
    : (line.contents ? line.contents.split(" + ") : [])
  if (items.length === 0) return ""
  return `<ul class="text-xs text-stone-500">${items.map((text) => `<li><bdi>${esc(text)}</bdi></li>`).join("")}</ul>`
}
