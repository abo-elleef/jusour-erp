import { Controller } from "@hotwired/stimulus"

// The storefront basket, kept in the visitor's browser (localStorage, one key
// per company): [{ listing_id, quantity }]. Prices are never stored here — the
// checkout page asks the server (storefront_orders#quote). Sits on <body> in the
// storefront layout; "Add to basket" buttons call #add, and the header count
// (target "count") follows every change, in this tab and in others.
//
// Each add button carries data-listing-id; an optional quantity input next to it
// is found with data-storefront-basket-target="quantity" inside the same
// [data-basket-item] wrapper.
export default class extends Controller {
  static targets = ["count"]
  static values = { key: String, addedLabel: String }

  connect() {
    this.refresh()
    this.onStorage = (event) => { if (event.key === this.keyValue) this.refresh() }
    window.addEventListener("storage", this.onStorage)
    this.onChanged = () => this.refresh()
    window.addEventListener("storefront-basket:changed", this.onChanged)
  }

  disconnect() {
    window.removeEventListener("storage", this.onStorage)
    window.removeEventListener("storefront-basket:changed", this.onChanged)
  }

  add(event) {
    event.preventDefault()
    const button = event.currentTarget
    const wrapper = button.closest("[data-basket-item]") || button.parentElement
    const input = wrapper?.querySelector("[data-storefront-basket-target='quantity']")
    const quantity = Math.max(1, parseInt(toLatinDigits(input?.value || "1"), 10) || 1)

    const items = readBasket(this.keyValue)
    const existing = items.find((item) => item.listing_id === button.dataset.listingId)
    if (existing) {
      existing.quantity = Math.min(9999, existing.quantity + quantity)
    } else {
      items.push({ listing_id: button.dataset.listingId, quantity })
    }
    writeBasket(this.keyValue, items)
    this.flash(button)
  }

  refresh() {
    const count = readBasket(this.keyValue).reduce((sum, item) => sum + item.quantity, 0)
    this.countTargets.forEach((el) => {
      el.textContent = count
      el.classList.toggle("hidden", count === 0)
    })
  }

  flash(button) {
    const label = button.querySelector("[data-label]") || button
    const original = label.textContent
    label.textContent = this.addedLabelValue || "✓"
    button.disabled = true
    setTimeout(() => {
      label.textContent = original
      button.disabled = false
    }, 1200)
  }
}

export function readBasket(key) {
  try {
    const items = JSON.parse(localStorage.getItem(key) || "[]")
    return Array.isArray(items)
      ? items.filter((i) => i && i.listing_id && Number.isInteger(i.quantity) && i.quantity > 0)
      : []
  } catch (_e) {
    return []
  }
}

export function writeBasket(key, items) {
  try {
    if (items.length === 0) localStorage.removeItem(key)
    else localStorage.setItem(key, JSON.stringify(items))
  } catch (_e) { /* private mode: the basket just won't survive a reload */ }
  window.dispatchEvent(new CustomEvent("storefront-basket:changed"))
}

export function toLatinDigits(text) {
  return String(text)
    .replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x0660))
    .replace(/[۰-۹]/g, (d) => String(d.charCodeAt(0) - 0x06f0))
}
