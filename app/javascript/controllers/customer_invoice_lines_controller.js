import { Controller } from "@hotwired/stimulus"

// Dynamic line editor for a customer (sales) invoice: add/remove rows, refresh
// the unit options when an ingredient is picked, and keep per-line and running
// totals live from quantity × unit price.
export default class extends Controller {
  // productsTotal / bundlesTotal: each section's own sum, in its header;
  // runningTotal: everything (the credit note's total).
  static targets = ["list", "template", "row", "runningTotal", "productsTotal", "bundlesTotal", "deliveryFeeInput",
                    "bundleList", "bundleTemplate", "bundleRow",
                    // Invoice discount (customer invoices only; the credit note form has none).
                    "discountType", "discountPercentWrap", "discountAmountWrap", "discountNotesWrap",
                    "discountPercent", "discountAmount", "subtotalDisplay", "discountRow",
                    "discountDisplay", "deliveryRow", "deliveryDisplay", "totalDisplay",
                    // Credit notes: the invoice being returned against, and the
                    // returned-bundles section (shown when that invoice has bundles).
                    "invoiceSelect", "bundleSection"]
  // bundles: { id: { price, contents } } — the bundles the form can pick.
  // invoicePrices (credit notes): { invoiceId: { ingredientId: { unit: paidPrice } } }.
  // invoiceBundles (credit notes): { invoiceId: [[label, invoiceBundleId], ...] } —
  // there `bundles` is keyed by invoice bundle, priced at what was paid.
  // loadedInvoices / invoiceDataUrl (credit notes): the invoices the three maps
  // above already cover; one found by the picker's server search is fetched
  // from invoiceDataUrl when picked.
  static values = { availableUnits: Object, sellingPrices: Object, bundles: Object, invoicePrices: Object,
                    invoiceBundles: Object, loadedInvoices: Array, invoiceDataUrl: String }

  connect() {
    this.bundleRowTargets.forEach((row) => this.showBundle(row))
    this.recalc()
  }

  addBundle(event) {
    event.preventDefault()
    this._seq = (this._seq || 0) + 1
    const html = this.bundleTemplateTarget.innerHTML.replace(/NEW_RECORD/g, `${Date.now()}${this._seq}`)
    this.bundleListTarget.insertAdjacentHTML("beforeend", html)
    if (this.hasBundleSectionTarget) this.fillBundleOptions(this.bundleRowTargets[this.bundleRowTargets.length - 1])
    this.recalc()
  }

  removeBundle(event) {
    event.preventDefault()
    const row = event.target.closest("[data-customer-invoice-lines-target='bundleRow']")
    if (row) this.dropBundleRow(row)
    this.recalc()
  }

  dropBundleRow(row) {
    const destroy = row.querySelector("input[data-role='destroy']")
    if (destroy && row.querySelector("input[name*='[id]']")?.value) {
      destroy.value = "1"
      row.style.display = "none"
    } else {
      row.remove()
    }
  }

  // Credit notes: the bundles of the chosen invoice that are left to return.
  currentInvoiceBundles() {
    if (!this.hasInvoiceSelectTarget) return []
    return (this.invoiceBundlesValue || {})[this.invoiceSelectTarget.value] || []
  }

  fillBundleOptions(row, options = this.currentInvoiceBundles()) {
    const select = row?.querySelector("[data-role='bundle']")
    if (!select) return
    const keep = select.value
    const prompt = select.querySelector("option[value='']")
    select.replaceChildren(...[prompt, ...options.map(([label, id]) => new Option(label, id))].filter(Boolean))
    select.value = options.some(([, id]) => id === keep) ? keep : ""
    this.showBundle(row)
  }

  // Another invoice: its bundles in every picker; none, and the section goes.
  refreshBundles() {
    if (!this.hasBundleSectionTarget) return
    const options = this.currentInvoiceBundles()
    this.bundleSectionTarget.classList.toggle("hidden", options.length === 0)
    this.bundleRowTargets.forEach((row) => {
      if (options.length === 0) this.dropBundleRow(row)
      else this.fillBundleOptions(row, options)
    })
  }

  bundleChanged(event) {
    const row = event.target.closest("[data-customer-invoice-lines-target='bundleRow']")
    if (row) {
      // Another bundle: shades picked for the old one don't apply.
      const picks = row.querySelector("[data-role='variant-picks']")
      if (picks) picks.value = "{}"
      this.showBundle(row)
    }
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
    // "Any version" items: one button each, the variant-picker opens it.
    const picksBox = row.querySelector("[data-role='bundle-picks']")
    if (picksBox) {
      const families = ((this.bundlesValue || {})[id] || {}).families || []
      picksBox.replaceChildren(...families.map((family) => {
        const button = document.createElement("button")
        button.type = "button"
        button.dataset.role = "variant-pick"
        button.dataset.action = "variant-picker#pickBundle"
        button.dataset.familyId = family.id
        button.dataset.familyName = family.name
        button.dataset.per = family.per
        if (family.caps) button.dataset.caps = JSON.stringify(family.caps)
        button.className = "block w-full text-start rounded-lg border px-2.5 py-1.5 text-xs font-medium"
        return button
      }))
      picksBox.classList.toggle("hidden", families.length === 0)
    }
    this.dispatch("bundle-updated", { detail: { row } })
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
    const suggested = this.paidPrice(row) ?? Number((this.sellingPricesValue || {})[hidden?.value])
    if (priceInput && suggested > 0) {
      priceInput.value = suggested.toFixed(2)
    }

    this.markDuplicates()
    this.recalc()
  }

  // A credit note against an invoice: the price the customer paid for this
  // product there (bundle share and invoice discount included), in the row's
  // unit — switching the unit to one the invoice used if needed. null when the
  // invoice didn't have the product.
  paidPrice(row) {
    if (!this.hasInvoiceSelectTarget || !this.invoiceSelectTarget.value) return null
    const productId = row.querySelector("input[name*='[ingredient_id]']")?.value
    const prices = ((this.invoicePricesValue || {})[this.invoiceSelectTarget.value] || {})[productId]
    if (!prices) return null
    const unitSelect = row.querySelector("select[data-role='unit']")
    if (unitSelect && prices[unitSelect.value] !== undefined) return Number(prices[unitSelect.value])
    const [unit, price] = Object.entries(prices)[0]
    if (unitSelect && [...unitSelect.options].some((o) => o.value === unit)) unitSelect.value = unit
    return Number(price)
  }

  // Picking, changing or clearing the invoice reprices the products already
  // listed: the paid price on that invoice, else the normal selling price.
  async invoiceChanged() {
    await this.loadInvoiceData(this.invoiceSelectTarget.value)
    this.refreshBundles()
    this.rowTargets.forEach((row) => {
      if (row.style.display === "none") return
      const productId = row.querySelector("input[name*='[ingredient_id]']")?.value
      const price = this.paidPrice(row) ?? Number((this.sellingPricesValue || {})[productId])
      const priceInput = row.querySelector("[data-role='price']")
      if (priceInput && price > 0) priceInput.value = price.toFixed(2)
    })
    this.recalc()
  }

  // Credit notes: an invoice from the server search brings its paid prices and
  // bundles left to return. If the fetch fails, the form carries on with list
  // prices and no bundles; saving still checks returns against the invoice.
  async loadInvoiceData(invoiceId) {
    if (!invoiceId || !this.hasInvoiceDataUrlValue || !this.invoiceDataUrlValue) return
    this._loaded ||= new Set(this.loadedInvoicesValue || [])
    if (this._loaded.has(invoiceId)) return

    try {
      const url = new URL(this.invoiceDataUrlValue, window.location.origin)
      url.searchParams.set("invoice_id", invoiceId)
      const response = await fetch(url, { headers: { Accept: "application/json" } })
      if (!response.ok) return
      const data = await response.json()
      this.invoicePricesValue = { ...(this.invoicePricesValue || {}), ...(data.prices || {}) }
      this.invoiceBundlesValue = { ...(this.invoiceBundlesValue || {}), ...(data.invoice_bundles || {}) }
      this.bundlesValue = { ...(this.bundlesValue || {}), ...(data.bundles || {}) }
      this._loaded.add(invoiceId)
    } catch {
      // Offline or a server error: keep list prices (see above).
    }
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
    let products = 0
    let bundles = 0
    this.rowTargets.forEach((row) => {
      if (row.style.display === "none") return
      const qty = parseFloat(row.querySelector("[data-role='qty']")?.value) || 0
      const price = this.toNumber(row.querySelector("[data-role='price']")?.value)
      const line = qty * price
      products += line
      // A row has more than one line-total element (mobile + desktop) — update all.
      row.querySelectorAll("[data-role='line-total']").forEach((el) => { el.textContent = this.format(line) })
    })
    this.bundleRowTargets.forEach((row) => {
      if (row.style.display === "none") return
      const qty = this.toNumber(row.querySelector("[data-role='bundle-qty']")?.value)
      const price = this.bundlePrice(row)
      const line = qty * price
      bundles += line
      const priceEl = row.querySelector("[data-role='bundle-price']")
      if (priceEl) priceEl.textContent = price ? this.format(price) : "—"
      row.querySelectorAll("[data-role='bundle-total']").forEach((el) => { el.textContent = this.format(line) })
      this.dispatch("bundle-updated", { detail: { row } })
    })
    if (this.hasProductsTotalTarget) this.productsTotalTarget.textContent = this.format(products)
    if (this.hasBundlesTotalTarget) this.bundlesTotalTarget.textContent = this.format(bundles)
    const subtotal = products + bundles
    const discount = this.discountAmount(subtotal)
    const fee = this.hasDeliveryFeeInputTarget ? this.toNumber(this.deliveryFeeInputTarget.value) : 0
    const total = subtotal - discount + fee
    if (this.hasRunningTotalTarget) this.runningTotalTarget.textContent = this.format(total)
    if (this.hasTotalDisplayTarget) {
      this.subtotalDisplayTarget.textContent = this.format(subtotal)
      this.discountDisplayTarget.textContent = `−${this.format(discount)}`
      this.discountRowTarget.classList.toggle("hidden", discount <= 0)
      this.deliveryDisplayTarget.textContent = this.format(fee)
      this.deliveryRowTarget.classList.toggle("hidden", fee <= 0)
      this.totalDisplayTarget.textContent = this.format(total)
      this.totalDisplayTarget.dataset.cents = Math.round(total * 100)
      this.dispatch("totalled")
    }
  }

  // Same rule as CustomerInvoice#computed_discount_cents: never more than the goods.
  discountAmount(subtotal) {
    if (!this.hasDiscountTypeTarget || subtotal <= 0) return 0
    const type = this.discountTypeTarget.value
    let discount = 0
    if (type === "percentage") discount = Math.round(subtotal * this.toNumber(this.discountPercentTarget.value)) / 100
    if (type === "fixed_amount") discount = this.toNumber(this.discountAmountTarget.value)
    return Math.min(Math.max(discount, 0), subtotal)
  }

  discountTypeChanged() {
    const type = this.discountTypeTarget.value
    this.discountPercentWrapTarget.classList.toggle("hidden", type !== "percentage")
    this.discountAmountWrapTarget.classList.toggle("hidden", type !== "fixed_amount")
    this.discountNotesWrapTarget.classList.toggle("hidden", type === "")
    this.recalc()
  }

  format(value) {
    return value.toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 })
  }
}
