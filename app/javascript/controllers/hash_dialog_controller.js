import { Controller } from "@hotwired/stimulus"

// Opens this <dialog> when the page is reached with a matching #hash, so a link
// elsewhere (e.g. ingredient_path(anchor: "adjust")) lands with it open. The
// hash is dropped afterwards so a reload doesn't reopen it.
export default class extends Controller {
  static values = { hash: String }

  connect() {
    if (window.location.hash !== `#${this.hashValue}`) return

    if (!this.element.open) this.element.showModal()
    const { pathname, search } = window.location
    history.replaceState(history.state, "", pathname + search)
  }
}
