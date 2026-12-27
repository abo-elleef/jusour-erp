import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["denom", "total", "hidden", "form"]
  static values = { confirm: String }

  connect() {
    this.recalculate()
  }

  recalculate() {
    let cents = 0
    this.denomTargets.forEach((input) => {
      const count = parseInt(input.value, 10) || 0
      cents += count * parseInt(input.dataset.cents, 10)
    })
    this.totalTarget.textContent = this.formatCents(cents)
    if (this.hasHiddenTarget) {
      this.hiddenTarget.value = (cents / 100).toFixed(2)
    }
    // Turbo reads the message when the form is submitted, so it always has the latest total.
    if (this.confirmValue && this.hasFormTarget) {
      this.formTarget.dataset.turboConfirm = this.confirmValue.replace("__AMOUNT__", this.formatCents(cents))
    }
  }

  // Only refreshes the hidden total. A zero count is a real answer (nothing sold,
  // no float), so it is the server that decides whether it is acceptable and says
  // why when it is not — blocking here made the button look dead.
  syncHidden() {
    this.recalculate()
  }

  formatCents(cents) {
    return new Intl.NumberFormat("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 }).format(cents / 100)
  }
}
