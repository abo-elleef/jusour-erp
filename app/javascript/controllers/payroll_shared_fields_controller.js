import { Controller } from "@hotwired/stimulus"

// Monthly payroll: the treasury and date picked once in the panel above the
// table also feed every row's Record / Pay button. Each row form carries
// hidden copies (rendered with the same defaults, so they still work without
// this script); this keeps them in step with the panel.
export default class extends Controller {
  static targets = ["treasurySource", "dateSource", "treasury", "date"]

  connect() {
    this.sync()
  }

  sync() {
    if (this.hasTreasurySourceTarget) {
      this.treasuryTargets.forEach((field) => { field.value = this.treasurySourceTarget.value })
    }
    if (this.hasDateSourceTarget) {
      this.dateTargets.forEach((field) => { field.value = this.dateSourceTarget.value })
    }
  }
}
