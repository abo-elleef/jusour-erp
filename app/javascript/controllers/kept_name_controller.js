import { Controller } from "@hotwired/stimulus"

// Merging categories: the name after the merge follows the category that is
// kept, until someone types a name of their own.
export default class extends Controller {
  static targets = ["choice", "name"]

  follow(event) {
    if (!this.hasNameTarget) return
    const names = this.choiceTargets.map((choice) => choice.dataset.name)
    const current = this.nameTarget.value.trim()
    if (current === "" || names.includes(current)) this.nameTarget.value = event.target.dataset.name
  }
}
