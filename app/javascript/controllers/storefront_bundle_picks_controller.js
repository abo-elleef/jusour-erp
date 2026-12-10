import { Controller } from "@hotwired/stimulus"

// A bundle page with "any version" items: the visitor picks how many of each
// version (− / +), up to the units the bundle holds of that family. The Add
// button's basket key carries the picks ("bundle:<id>|<ingredient_id>*<units>",
// units per bundle, see Bundle.basket_key_with_picks) and stays off until every
// family is filled exactly.
export default class extends Controller {
  static targets = ["add"]
  static values = { key: String }

  connect() {
    this.update()
  }

  more(event) { this.change(event, 1) }
  less(event) { this.change(event, -1) }

  change(event, step) {
    const choice = event.currentTarget.closest("[data-role='choice']")
    const section = choice.closest("[data-family]")
    const units = choice.querySelector("[data-role='units']")
    const next = Number(units.textContent) + step
    if (next < 0 || (step > 0 && this.picked(section) >= Number(section.dataset.per))) return
    units.textContent = String(next)
    this.update()
  }

  picked(section) {
    return [...section.querySelectorAll("[data-role='units']")].reduce((sum, el) => sum + Number(el.textContent), 0)
  }

  update() {
    const sections = [...this.element.querySelectorAll("[data-family]")]
    let complete = true
    const parts = []
    sections.forEach((section) => {
      const per = Number(section.dataset.per)
      const picked = this.picked(section)
      const full = picked === per
      complete &&= full
      const counter = section.querySelector("[data-role='counter']")
      counter.textContent = `${picked} / ${per}`
      counter.classList.toggle("bg-green-100", full)
      counter.classList.toggle("text-green-800", full)
      section.querySelectorAll("[data-role='choice']").forEach((choice) => {
        const units = Number(choice.querySelector("[data-role='units']").textContent)
        if (units > 0) parts.push(`${choice.dataset.variantId}*${units}`)
        choice.classList.toggle("!border-(--sf-primary)", units > 0)
        choice.querySelector("[data-action$='#less']").disabled = units === 0
        choice.querySelector("[data-action$='#more']").disabled = full
      })
    })
    if (!this.hasAddTarget) return
    parts.sort()
    this.addTarget.dataset.listingId = [this.keyValue, ...parts].join("|")
    this.addTarget.disabled = !complete
  }
}
