import { Controller } from "@hotwired/stimulus"

// Live check on a typed stock count (stock take rows, the Count now box).
// Shows what the count comes to in the base unit whenever another unit is
// picked ("= 25,000,000 g"), and flags a count far above the system balance —
// usually a number typed in one unit and saved in a bigger one. The server
// refuses such a count until it is confirmed (StockTakeItem.large_count?,
// same factor); this only warns while typing.
const DIGITS = { "٠": "0", "١": "1", "٢": "2", "٣": "3", "٤": "4", "٥": "5", "٦": "6", "٧": "7", "٨": "8", "٩": "9", "٫": "." }

export default class extends Controller {
  static targets = ["quantity", "unit", "hint", "saved"]
  static values = {
    expected: Number,       // system balance, base unit
    factors: Object,        // unit => base units per unit
    baseUnit: String,
    baseLabel: String,
    factor: { type: Number, default: 5 },
    largeText: String       // "%{times}× the system balance (%{expected}) — check the unit"
  }

  connect() {
    this.savedEntry = this.entry
    this.check()
  }

  // A save refreshed the spelled-out count: it now matches what is typed.
  savedTargetConnected() {
    this.savedEntry = this.entry
    this.check()
  }

  get entry() {
    return `${this.quantityTarget.value}|${this.hasUnitTarget ? this.unitTarget.value : ""}`
  }

  check() {
    if (!this.hasHintTarget) return
    // A saved count is already spelled out in units; that goes away as soon as
    // the entry changes, and the live hint takes over.
    const showsSaved = this.hasSavedTarget && this.entry === this.savedEntry
    if (this.hasSavedTarget) this.savedTarget.hidden = !showsSaved
    const raw = this.quantityTarget.value.replace(/[٠-٩٫]/g, (d) => DIGITS[d]).trim()
    const typed = raw === "" ? NaN : Number(raw)
    const unit = this.hasUnitTarget ? this.unitTarget.value : this.baseUnitValue
    const per = this.factorsValue[unit] ?? 1

    if (Number.isNaN(typed)) return this.show("", false)

    const base = typed * per
    const parts = []
    if (unit !== this.baseUnitValue && !showsSaved) parts.push(`= ${this.fmt(base)} ${this.baseLabelValue}`)

    const large = this.expectedValue > 0 && base > this.expectedValue * this.factorValue
    if (large) {
      const times = Math.round(base / this.expectedValue)
      parts.push(this.largeTextValue
        .replace("%{times}", this.fmt(times))
        .replace("%{expected}", `${this.fmt(this.expectedValue)} ${this.baseLabelValue}`))
    }
    this.show(parts.join(" · "), large)
  }

  show(text, large) {
    this.hintTarget.textContent = text
    this.hintTarget.hidden = text === ""
    this.hintTarget.classList.toggle("text-red-700", large)
    this.hintTarget.classList.toggle("font-semibold", large)
    this.hintTarget.classList.toggle("text-gray-500", !large)
    this.quantityTarget.classList.toggle("border-red-400", large)
    this.quantityTarget.classList.toggle("bg-red-50", large)
  }

  fmt(n) {
    return Number(n).toLocaleString("en-US", { maximumFractionDigits: 3 })
  }
}
