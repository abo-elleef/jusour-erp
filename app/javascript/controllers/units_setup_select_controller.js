import { Controller } from "@hotwired/stimulus"

// Units setup: a header box that ticks / unticks every row, and a submit
// button that is disabled (with a hover reason) when nothing can be sent.
// A server-side block (open drawers) wins over the live "nothing ticked" one.
export default class extends Controller {
  static targets = ["all", "item", "submit", "reason"]
  static values = { blockedReason: String, noneReason: String }

  connect() {
    this.sync()
  }

  toggle() {
    this.itemTargets.forEach((box) => { box.checked = this.allTarget.checked })
    this.sync()
  }

  sync() {
    const total = this.itemTargets.length
    const ticked = this.itemTargets.filter((box) => box.checked).length

    if (this.hasAllTarget) {
      this.allTarget.checked = total > 0 && ticked === total
      this.allTarget.indeterminate = ticked > 0 && ticked < total
    }

    if (!this.hasSubmitTarget) return
    const reason = this.blockedReasonValue || (ticked === 0 ? this.noneReasonValue : "")
    this.submitTarget.disabled = reason !== ""
    if (this.hasReasonTarget) {
      this.reasonTarget.textContent = reason
      this.reasonTarget.closest("[data-tooltip-wrap]")?.toggleAttribute("data-has-reason", reason !== "")
    }
  }
}
