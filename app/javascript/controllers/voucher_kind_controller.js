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
    // With no document behind it, the notes are the only thing that says what
    // the money was for.
    if (this.hasNotesTarget) this.notesTarget.required = kind === "category"
  }
}
