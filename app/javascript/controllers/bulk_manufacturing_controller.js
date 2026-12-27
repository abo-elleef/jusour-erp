import { Controller } from "@hotwired/stimulus"

// Intercepts bulk production submit and shows a summary confirm. Bulk recording
// moves stock for every filled row and is hard to undo, so the operator must
// see the list before it goes through.
export default class extends Controller {
  static targets = ["row"]
  static values = {
    warning: String,
    noneFilled: String,
    heading: String
  }

  connect() {
    this.confirmed = false
    this.locationChanged()
  }

  // Leaves out the templates not recorded by hand at the chosen location
  // (automatic there, or not made there). Their fields are disabled so a
  // quantity typed before switching location is not sent.
  locationChanged() {
    const locationId = this.element.querySelector("[data-bulk-location]")?.value
    let index = 0
    this.rowTargets.forEach((row) => {
      const leftOut = Boolean(locationId) && (row.dataset.notByHandAt || "").split(" ").includes(locationId)
      row.hidden = leftOut
      row.querySelectorAll("input, select").forEach((field) => { field.disabled = leftOut })
      if (!leftOut) row.querySelector("[data-bulk-index]").textContent = String(++index)
    })
  }

  submit(event) {
    if (this.confirmed) return

    event.preventDefault()
    event.stopImmediatePropagation()

    const filled = this.filledRows()
    if (filled.length === 0) {
      window.alert(this.noneFilledValue)
      return
    }

    const location = this.element.querySelector("[data-bulk-location]")
    const date = this.element.querySelector("[data-bulk-date]")
    const heading = this.headingValue
      .replaceAll("{{count}}", String(filled.length))
      .replaceAll("{{location}}", location?.selectedOptions?.[0]?.textContent?.trim() || "")
      .replaceAll("{{date}}", date?.value || "")
    const message = [heading, "", this.warningValue, "", ...filled].join("\n")
    if (!window.confirm(message)) return

    this.confirmed = true
    this.element.requestSubmit()
  }

  filledRows() {
    return this.rowTargets.filter((row) => !row.hidden).flatMap((row) => {
      const qty = row.querySelector("[data-bulk-qty]")
      if (!qty || qty.value === "" || Number(qty.value) <= 0) return []

      const unitSelect = row.querySelector("[data-bulk-unit]")
      const unit = unitSelect?.selectedOptions?.[0]?.textContent?.trim() || row.dataset.unitLabel || ""
      const name = row.dataset.name || ""
      return [`• ${name} — ${qty.value} ${unit}`.trim()]
    })
  }
}
