import { Controller } from "@hotwired/stimulus"

// The payment rows of an invoice paid by several methods. Shown (and submitted)
// only while "Several payments" is chosen. An added row follows what is still
// uncovered until its amount is typed; the line below says how much is left.
export default class extends Controller {
  static targets = ["list", "row", "template", "left"]
  static values = { received: Number, proofIds: Array }

  connect() {
    this.dueCents = null
    this.refresh()
  }

  // sale-fulfillment:changed — the payment method, total or credit changed.
  sync({ detail: { method, dueCents } }) {
    const on = method === "split"
    this.element.disabled = !on
    this.element.hidden = !on
    this.dueCents = dueCents
    if (on && this.liveRows().length === 0 && this.receivedValue === 0) {
      this.add()
      this.add()
    }
    this.refresh()
  }

  add() {
    const id = `${Date.now()}${this.rowTargets.length}`
    this.listTarget.insertAdjacentHTML("beforeend", this.templateTarget.innerHTML.replace(/NEW_RECORD/g, id))
    const row = this.listTarget.lastElementChild
    if (this.liveRows().length > 1 && !this.autoRow()) row.dataset.auto = "true"
    this.refresh()
  }

  remove(event) {
    const row = event.target.closest("[data-invoice-payments-target='row']")
    // A saved row stays in the form, marked, so the server deletes it. Its id
    // field sits beside the row, so it is submitted either way.
    this.field(row, "destroy").value = "1"
    row.hidden = true
    row.querySelectorAll("[required]").forEach((input) => { input.required = false })
    this.refresh()
  }

  refresh(event) {
    if (event?.type === "input") delete event.target.closest("[data-invoice-payments-target='row']").dataset.auto
    this.liveRows().forEach((row) => {
      const method = this.field(row, "method").value
      this.field(row, "proof").classList.toggle("hidden", ["", "cash", "cash_on_delivery"].includes(method))
      this.field(row, "proof-required").classList.toggle("hidden", !this.proofIdsValue.includes(method))
    })
    if (this.dueCents === null) return
    this.fillAutoRow()
    const left = this.leftCents()
    const label = left < 0 ? this.leftTarget.dataset.overLabel : this.leftTarget.dataset.label
    this.leftTarget.textContent = `${label}: ${this.format(Math.abs(left))}`
    this.leftTarget.classList.toggle("text-emerald-700", left === 0)
    this.leftTarget.classList.toggle("text-red-700", left !== 0)
  }

  fillAutoRow() {
    const row = this.autoRow()
    if (!row) return
    const amount = this.field(row, "amount")
    amount.value = ""
    const left = this.leftCents()
    if (left > 0) amount.value = (left / 100).toFixed(2)
  }

  autoRow() {
    return this.liveRows().find((row) => row.dataset.auto)
  }

  leftCents() {
    const typed = this.liveRows().reduce((sum, row) => sum + Math.round((parseFloat(this.field(row, "amount").value) || 0) * 100), 0)
    return (this.dueCents || 0) - this.receivedValue - typed
  }

  liveRows() {
    return this.rowTargets.filter((row) => !row.hidden)
  }

  field(row, role) {
    return row.querySelector(`[data-role='${role}']`)
  }

  format(cents) {
    return (cents / 100).toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 })
  }
}
