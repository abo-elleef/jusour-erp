import { Controller } from "@hotwired/stimulus"

// Bundle form: add/remove product rows and keep the list price (what the
// products cost one by one) and the saving against the bundle price live.
export default class extends Controller {
  static targets = ["list", "template", "row", "price", "listTotal", "saving"]
  static values = { sellingPrices: Object }

  connect() { this.recalc() }

  add(event) {
    event.preventDefault()
    this._seq = (this._seq || 0) + 1
    const html = this.templateTarget.innerHTML.replace(/NEW_RECORD/g, `${Date.now()}${this._seq}`)
    this.listTarget.insertAdjacentHTML("beforeend", html)
    this.recalc()
  }

  remove(event) {
    event.preventDefault()
    const row = event.target.closest("[data-bundle-items-target='row']")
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

  toNumber(value) {
    const ascii = String(value || "")
      .replace(/[٠-٩]/g, (d) => d.charCodeAt(0) - 0x0660)
      .replace(/[۰-۹]/g, (d) => d.charCodeAt(0) - 0x06F0)
      .replace(/[٫]/g, ".")
    return parseFloat(ascii) || 0
  }

  recalc() {
    let list = 0
    this.rowTargets.forEach((row) => {
      if (row.style.display === "none") return
      const id = row.querySelector("input[name*='[ingredient_id]']")?.value
      const qty = this.toNumber(row.querySelector("[data-role='qty']")?.value)
      const unit = Number((this.sellingPricesValue || {})[id]) || 0
      const line = unit * qty
      list += line
      row.querySelectorAll("[data-role='line-list']").forEach((el) => { el.textContent = this.format(line) })
    })
    if (this.hasListTotalTarget) this.listTotalTarget.textContent = this.format(list)
    if (this.hasSavingTarget) {
      const price = this.hasPriceTarget ? this.toNumber(this.priceTarget.value) : 0
      const saving = list - price
      this.savingTarget.textContent = this.format(saving)
      // A bundle that costs more than its products reads red, as on the show page.
      this.savingTarget.classList.toggle("text-green-700", saving > 0)
      this.savingTarget.classList.toggle("text-red-700", saving <= 0 && list > 0)
    }
  }

  format(value) {
    return value.toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 })
  }
}
