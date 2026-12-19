import { Controller } from "@hotwired/stimulus"

// What a voucher is for decides which fields it has. Each part lists the kinds
// it belongs to; the others are hidden and disabled, and the browser leaves a
// disabled fieldset's fields out of the form.
export default class extends Controller {
  static targets = ["choice", "part", "notes"]

  // Again on connect: the browser restores the picked radio on Back, after the
  // server has drawn the form with nothing picked.
  connect() {
    this.apply()
  }

  apply() {
    const kind = this.choiceTargets.find((choice) => choice.checked)?.value
    this.partTargets.forEach((part) => {
      const on = part.dataset.kinds.split(" ").includes(kind)
      part.hidden = !on
      part.disabled = !on
    })
    this.offerOther(kind !== "account")
    // With no document behind it, the notes are the only thing that says what
    // the money was for.
    if (this.hasNotesTarget) this.notesTarget.required = kind === "category"
  }

  // Money on account needs a party the system knows, so "Other — not in the
  // system" is not offered there. Disabled as well as hidden: some browsers
  // still list a hidden option.
  offerOther(offered) {
    const option = this.element.querySelector("select[name='party_kind'] option[value='__other__']")
    if (!option) return

    option.hidden = !offered
    option.disabled = !offered
    const select = option.closest("select")
    if (offered || select.value !== option.value) return

    select.value = ""
    select.dispatchEvent(new Event("change", { bubbles: true }))
  }
}
