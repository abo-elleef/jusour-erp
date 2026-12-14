import { Controller } from "@hotwired/stimulus"

// Customers > At risk: one shared "log a contact" dialog and one "decision"
// dialog. A row's icon points the form at that client and opens it. The
// decision form asks for a date (will order again / paused) or a lost reason
// (lost; "other" makes the note required).
export default class extends Controller {
  static targets = ["logDialog", "logForm", "decisionDialog", "decisionForm", "name",
                    "dateField", "dateInput", "reasonField", "reasonInput", "noteInput"]

  openLog(event) {
    this.open(event.currentTarget, this.logFormTarget, this.logDialogTarget)
  }

  openDecision(event) {
    this.open(event.currentTarget, this.decisionFormTarget, this.decisionDialogTarget)
    this.outcomeChanged()
  }

  open(button, form, dialog) {
    form.reset()
    form.action = button.dataset.url
    this.nameTargets.forEach((el) => { el.textContent = button.dataset.name })
    dialog.showModal()
  }

  outcomeChanged() {
    const outcome = this.decisionFormTarget.querySelector("input[name='customer_activity[outcome]']:checked")?.value
    const lost = outcome === "lost"
    this.dateFieldTarget.hidden = lost
    this.dateInputTarget.required = !lost
    this.reasonFieldTarget.hidden = !lost
    this.reasonInputTarget.required = lost
    this.noteInputTarget.required = lost && this.reasonInputTarget.value === "other"
  }

  backdropClose(event) {
    if (event.target === event.currentTarget) event.currentTarget.close()
  }

  closeAll() {
    this.logDialogTarget.close()
    this.decisionDialogTarget.close()
  }
}
