import { Controller } from "@hotwired/stimulus"

// A GET filter form whose subject lives in the URL path rather than in a query
// param — e.g. /admin/inventory/ingredients/:id/adjustments. Picking another
// subject points the form at that subject's page and submits it, so whatever
// filters are in the form come along.
//
//   <form data-controller="path-switch"
//         data-path-switch-template-value="/admin/inventory/ingredients/__ID__/adjustments">
//     <div data-action="searchable-select:change->path-switch#go"> … </div>
//
// frame (optional): the Turbo frame the switch should load into. A form that
// normally reloads one frame (a page tab) sets "_top" so switching subject
// opens the other subject's whole page instead.
export default class extends Controller {
  static values = { template: String, frame: String }

  go(event) {
    const id = event.detail?.value
    if (!id) return

    this.element.action = this.templateValue.replace("__ID__", encodeURIComponent(id))
    if (this.hasFrameValue) this.element.dataset.turboFrame = this.frameValue
    this.element.requestSubmit()
  }
}
