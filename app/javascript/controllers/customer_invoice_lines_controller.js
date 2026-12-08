import { Controller } from "@hotwired/stimulus"

// Dynamic line editor for a customer (sales) invoice: add/remove rows, refresh
// the unit options when an ingredient is picked, and keep per-line and running
// totals live from quantity × unit price.
export default class extends Controller {
  static targets = ["list", "template", "row", "runningTotal", "deliveryFeeInput",
                    "bundleList", "bundleTemplate", "bundleRow"]
  // bundles: { id: { price, contents } } — the bundles the form can pick.
  static values = { availableUnits: Object, sellingPrices: Object, bundles: Object }

  connect() {
    this.bundleRowTargets.forEach((row) => this.showBundle(row))
    this.recalc()
  }

  addBundle(event) {
    event.preventDefault()
    this._seq = (this._seq || 0) + 1
    const html = this.bundleTemplateTarget.innerHTML.replace(/NEW_RECORD/g, `${Date.now()}${this._seq}`)
    this.bundleListTarget.insertAdjacentHTML("beforeend", html)
    this.recalc()
  }

  removeBundle(event) {
    event.preventDefault()
    const row = event.target.closest("[data-customer-invoice-lines-target='bundleRow']")
    if (!row) return
    const destroy = row.querySelector("input[data-role='destroy']")
    if (destroy && row.querySelector("input[name*='[id]']")?.value) {
      destroy.value = "1"
      row.style.display = "none"
    } else {
      row.remove()
    }
    this.recalc()
  }

  bundleChanged(event) {
    const row = event.target.closest("[data-customer-invoice-lines-target='bundleRow']")
    if (row) this.showBundle(row)
    this.recalc()
  }

  // A saved row keeps the price copied onto the invoice; a new pick (or a
  // swapped bundle) shows the bundle's current price, as the server will.
  bundlePrice(row) {
    const id = row.querySelector("[data-role='bundle']")?.value
    const priceEl = row.querySelector("[data-role='bundle-price']")
    if (id && priceEl?.dataset.savedBundleId === id && priceEl.dataset.savedPrice !== undefined) {
      return Number(priceEl.dataset.savedPrice) || 0
    }
    return Number(((this.bundlesValue || {})[id] || {}).price) || 0
  }

  showBundle(row) {
    const id = row.querySelector("[data-role='bundle']")?.value
    const contents = row.querySelector("[data-role='bundle-contents']")
    if (contents) {
      // One product per line.
      const items = ((this.bundlesValue || {})[id] || {}).contents || []
      contents.replaceChildren(...items.map((text) => {
        // <bdi> keeps a Latin name readable while the line follows the page direction.
        const li = document.createElement("li")
        const bdi = document.createElement("bdi")
        bdi.textContent = text
        li.append(bdi)
        return li
      }))
    }
  }

  add(event) {
    event.preventDefault()
    this._seq = (this._seq || 0) + 1
    const html = this.templateTarget.innerHTML.replace(/NEW_RECORD/g, `${Date.now()}${this._seq}`)
    this.listTarget.insertAdjacentHTML("beforeend", html)
    this.markDuplicates()
    this.recalc()
  }

  remove(event) {
    event.preventDefault()
    const row = event.target.closest("[data-customer-invoice-lines-target='row']")
    if (!row) return
    const destroy = row.querySelector("input[data-role='destroy']")
    if (destroy) {
      destroy.value = "1"
      row.style.display = "none"
    } else {
      row.remove()
    }
    this.markDuplicates()
    this.recalc()
  }

  // Repopulate a row's unit <select> from the chosen ingredient's available units.
  ingredientChanged(event) {
    const row = event.target.closest("[data-customer-invoice-lines-target='row']")
    if (!row) return
    const hidden = row.querySelector("input[name*='[ingredient_id]']")
    const unitSelect = row.querySelector("select[data-role='unit']")
    const units = (this.availableUnitsValue || {})[hidden?.value] || []
    if (unitSelect && units.length) {
      unitSelect.innerHTML = units.map(([label, val]) => `<option value="${val}">${label}</option>`).join("")
    }

    // Start the unit price at the product's selling price. A new product
    // replaces the old one's price; the user may then type their own (the line
    // is marked "price changed" on save when it differs).
    const priceInput = row.querySelector("[data-role='price']")
    const suggested = Number((this.sellingPricesValue || {})[hidden?.value])
    if (priceInput && suggested > 0) {
      priceInput.value = suggested.toFixed(2)
    }

    this.markDuplicates()
    this.recalc()
  }

  // Flag rows that repeat a product already on the invoice, so the user notices
  // before saving. Same visual language as repeated lines on transfer templates.
  markDuplicates() {
    const counts = {}
    const visibleRows = this.rowTargets.filter((row) => row.style.display !== "none")

    visibleRows.forEach((row) => {
      const id = row.querySelector("input[name*='[ingredient_id]']")?.value
      if (id) counts[id] = (counts[id] || 0) + 1
    })

    visibleRows.forEach((row) => {
      const id = row.querySelector("input[name*='[ingredient_id]']")?.value
      const repeated = !!id && counts[id] > 1
      row.classList.toggle("bg-amber-50/80", repeated)
      const badge = row.querySelector("[data-role='duplicate-badge']")
      if (badge) badge.classList.toggle("hidden", !repeated)
    })
  }

  // Prices may be typed with Arabic-Indic digits; arabic-numerals normally
  // converts them first, but don't rely on listener order.
  toNumber(value) {
    const ascii = String(value || "")
      .replace(/[\u0660-\u0669]/g, (d) => d.charCodeAt(0) - 0x0660)
      .replace(/[\u06F0-\u06F9]/g, (d) => d.charCodeAt(0) - 0x06F0)
      .replace(/[\u066B]/g, ".")
    return parseFloat(ascii) || 0
  }

  recalc() {
    let total = 0
    this.rowTargets.forEach((row) => {
      if (row.style.display === "none") return
      const qty = parseFloat(row.querySelector("[data-role='qty']")?.value) || 0
      const price = this.toNumber(row.querySelector("[data-role='price']")?.value)
      const line = qty * price
      total += line
      // A row has more than one line-total element (mobile + desktop) — update all.
      row.querySelectorAll("[data-role='line-total']").forEach((el) => { el.textContent = this.format(line) })
    })
    this.bundleRowTargets.forEach((row) => {
      if (row.style.display === "none") return
      const qty = this.toNumber(row.querySelector("[data-role='bundle-qty']")?.value)
      const price = this.bundlePrice(row)
      const line = qty * price
      total += line
      const priceEl = row.querySelector("[data-role='bundle-price']")
      if (priceEl) priceEl.textContent = price ? `${this.format(price)} ×` : ""
      row.querySelectorAll("[data-role='bundle-total']").forEach((el) => { el.textContent = this.format(line) })
    })
    if (this.hasDeliveryFeeInputTarget) total += parseFloat(this.deliveryFeeInputTarget.value) || 0
    if (this.hasRunningTotalTarget) this.runningTotalTarget.textContent = this.format(total)
  }

  format(value) {
    return value.toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 })
  }
}
