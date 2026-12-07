import { Controller } from "@hotwired/stimulus"

// Delivery address on the customer invoice form. When the customer changes,
// loads that customer's saved addresses into the picker and fills the address
// box with their default one. Picking a saved address copies it into the box;
// the box is what is saved on the invoice. With no saved address, "save to
// customer" is ticked so the typed address is kept on the customer too.
export default class extends Controller {
  static targets = ["select", "selectWrap", "input", "saveCheckbox", "saveWrap", "emptyHint"]
  static values = { url: String, customerField: String, newLabel: String }

  connect() {
    this.onCustomerChange = this.onCustomerChange.bind(this)
    window.addEventListener("change", this.onCustomerChange)
    this.refreshState()
  }

  disconnect() {
    window.removeEventListener("change", this.onCustomerChange)
  }

  async onCustomerChange(event) {
    if (event.target.name !== this.customerFieldValue) return

    const customerId = event.target.value
    const addresses = customerId ? await this.fetchAddresses(customerId) : []
    this.fillSelect(addresses)
    const preferred = addresses.find((a) => a.default) || addresses[0]
    this.inputTarget.value = preferred ? preferred.address : ""
    this.selectTarget.value = preferred ? preferred.id : ""
    this.saveCheckboxTarget.checked = addresses.length === 0
    this.refreshState()
  }

  async fetchAddresses(customerId) {
    const url = new URL(this.urlValue, window.location.origin)
    url.searchParams.set("customer_id", customerId)
    try {
      const response = await fetch(url, { headers: { Accept: "application/json" } })
      return response.ok ? await response.json() : []
    } catch {
      return []
    }
  }

  fillSelect(addresses) {
    this.selectTarget.innerHTML = ""
    addresses.forEach((a) => this.selectTarget.add(new Option(a.label, a.id)))
    this.selectTarget.add(new Option(this.newLabelValue, ""))
    this.selectTarget.querySelectorAll("option").forEach((option, i) => {
      if (addresses[i]) option.dataset.address = addresses[i].address
    })
  }

  pick() {
    const option = this.selectTarget.selectedOptions[0]
    this.inputTarget.value = option?.dataset.address || ""
    if (!option?.dataset.address) this.inputTarget.focus()
    this.refreshState()
  }

  refreshState() {
    const savedCount = this.selectTarget.querySelectorAll("option[data-address]").length
    this.selectWrapTarget.hidden = savedCount === 0
    this.emptyHintTarget.hidden = savedCount > 0
    // Offer "save to customer" only for an address the customer doesn't have yet.
    const option = this.selectTarget.selectedOptions[0]
    const isSaved = Boolean(option?.dataset.address) && option.dataset.address === this.inputTarget.value
    this.saveWrapTarget.hidden = isSaved
  }
}
