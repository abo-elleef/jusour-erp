import { Controller } from "@hotwired/stimulus"

// Credit note form: the "Against invoice" picker lists only the picked
// customer's invoices. Changing the customer fetches that customer's recent
// invoices (invoice_search?customer_id=) and swaps them in; typing then
// searches that customer only. An invoice of another customer is cleared, and
// customer-invoice-lines reprices the lines from the "change" it gets. Picking
// an invoice while no customer is set fills in that invoice's customer.
//
// searchable-select reads its options from the closest
// [data-searchable-select-options] each time it opens, so swapping that
// attribute is all it needs.
export default class extends Controller {
  static targets = ["customerField", "customerPicker", "invoiceField", "invoicePicker", "invoiceOptions"]
  static values = { searchUrl: String, noInvoiceLabel: String }

  async customerChanged() {
    const customerId = this.customerFieldTarget.value
    this.invoicePickerTarget.dataset.searchableSelectSearchUrlValue = this.searchUrl(customerId)
    if (!customerId) return

    const request = (this._request = (this._request || 0) + 1)
    let invoices
    try {
      const url = new URL(this.searchUrl(customerId), window.location.origin)
      const response = await fetch(url, { headers: { Accept: "application/json" } })
      if (!response.ok) return
      invoices = await response.json()
    } catch {
      return // Offline or a server error: the list stays as it was.
    }
    if (request !== this._request || this.customerFieldTarget.value !== customerId) return

    // Keep the picked invoice listed even if older than the ones fetched.
    const picked = this.currentInvoiceOption()
    const keep = picked && String(picked.customer_id) === String(customerId) &&
                 !invoices.some((option) => String(option.value) === String(picked.value))
    this.setInvoiceOptions([{ value: "", label: this.noInvoiceLabelValue }, ...(keep ? [picked] : []), ...invoices])

    if (picked && String(picked.customer_id) !== String(customerId)) this.clearInvoice()
  }

  invoiceChanged() {
    if (this.customerFieldTarget.value) return
    const picked = this.currentInvoiceOption()
    if (!picked || !picked.customer_id) return

    const customer = this.optionsOf(this.customerPickerTarget)
      .find((option) => String(option.value) === String(picked.customer_id))
    this.customerFieldTarget.value = picked.customer_id
    const input = this.customerPickerTarget.querySelector("[data-searchable-select-target='input']")
    if (input && customer) input.value = customer.label
    this.customerFieldTarget.dispatchEvent(new Event("change", { bubbles: true }))
  }

  // private

  searchUrl(customerId) {
    const url = new URL(this.searchUrlValue, window.location.origin)
    if (customerId) url.searchParams.set("customer_id", customerId)
    return url.pathname + url.search
  }

  currentInvoiceOption() {
    const value = this.invoiceFieldTarget.value
    if (!value) return null
    return this.optionsOf(this.invoiceOptionsTarget).find((option) => String(option.value) === String(value)) || null
  }

  optionsOf(element) {
    const holder = element.closest("[data-searchable-select-options]")
    try {
      return JSON.parse(holder?.dataset.searchableSelectOptions || "[]")
    } catch {
      return []
    }
  }

  setInvoiceOptions(options) {
    this.invoiceOptionsTarget.dataset.searchableSelectOptions = JSON.stringify(options)
  }

  clearInvoice() {
    this.invoiceFieldTarget.value = ""
    const input = this.invoicePickerTarget.querySelector("[data-searchable-select-target='input']")
    if (input) input.value = ""
    this.invoiceFieldTarget.dispatchEvent(new Event("change", { bubbles: true }))
  }
}
