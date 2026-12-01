import { Controller } from "@hotwired/stimulus"

// A split option group in the POS add popup: instead of picking one option,
// the cashier spreads the meal's pieces across them (12 pieces: 4 hot + 8 cold).
//
// Each option has a count field. With two options (the usual hot / cold),
// typing or stepping one sets the other to the rest, so the cashier only ever
// enters one number. Quick buttons: "all <option>" and "half".
//
// The popup can't add the item until every split group adds up to its total:
// submit is stopped here and the focus goes to the group that is short, so the
// server never sees a split that would deduct the wrong pieces.
export default class extends Controller {
  static targets = ["group"]

  connect() {
    this.groupTargets.forEach((group) => this.render(group))
  }

  // A count typed by hand (arabic-numerals has already turned ٤ into 4).
  type(event) {
    const input = event.target
    const cleaned = input.value.replace(/\D/g, "")
    if (cleaned !== input.value) input.value = cleaned
    const group = this.groupOf(input)
    this.clamp(group, input)
    this.balance(group, input)
    this.render(group)
  }

  step(event) {
    event.preventDefault()
    const input = this.element.querySelector(`#${event.currentTarget.dataset.splitFor}`)
    const group = this.groupOf(input)
    input.value = this.valueOf(input) + Number(event.currentTarget.dataset.delta)
    this.clamp(group, input)
    this.balance(group, input)
    this.render(group)
  }

  // "All hot": every piece on one option.
  all(event) {
    event.preventDefault()
    const group = this.groupOf(event.currentTarget)
    const chosen = event.currentTarget.dataset.splitFor
    this.inputs(group).forEach((input) => { input.value = input.id === chosen ? this.total(group) : 0 })
    this.render(group)
  }

  // Half and half; an odd extra piece goes to the first option, and the
  // cashier moves it with one tap if the customer wants it the other way.
  half(event) {
    event.preventDefault()
    const group = this.groupOf(event.currentTarget)
    const [first, second] = this.inputs(group)
    first.value = Math.ceil(this.total(group) / 2)
    second.value = this.total(group) - this.valueOf(first)
    this.render(group)
  }

  guard(event) {
    const short = this.groupTargets.find((group) => this.sum(group) !== this.total(group))
    if (!short) return
    event.preventDefault()
    short.dataset.splitInvalid = "true"
    this.inputs(short)[0]?.focus()
  }

  // ---- helpers ------------------------------------------------------------

  groupOf(element) {
    return element.closest("[data-split-choice-target='group']")
  }

  inputs(group) {
    return [...group.querySelectorAll("input[data-split-count]")]
  }

  total(group) {
    return Number(group.dataset.splitTotal)
  }

  valueOf(input) {
    return Number.parseInt(input.value, 10) || 0
  }

  sum(group) {
    return this.inputs(group).reduce((total, input) => total + this.valueOf(input), 0)
  }

  clamp(group, input) {
    const value = Math.max(0, Math.min(this.valueOf(input), this.total(group)))
    if (input.value !== "" || value !== 0) input.value = value
  }

  // With two options, the other one is always the rest.
  balance(group, changed) {
    const inputs = this.inputs(group)
    if (inputs.length !== 2) return
    const other = inputs.find((input) => input !== changed)
    other.value = this.total(group) - this.valueOf(changed)
  }

  render(group) {
    const left = this.total(group) - this.sum(group)
    const status = group.querySelector("[data-split-status]")
    const done = left === 0
    if (done) delete group.dataset.splitInvalid
    group.dataset.splitDone = done ? "true" : "false"
    if (!status) return
    status.textContent = done ? status.dataset.doneText : status.dataset.leftText.replace("%{count}", Math.abs(left))
  }
}
