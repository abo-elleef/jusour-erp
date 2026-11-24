import { Controller } from "@hotwired/stimulus"

// A GET filter form whose subject lives in the URL path rather than in a query
// param — e.g. /admin/inventory/ingredients/:id/adjustments. Picking another
// subject points the form at that subject's page and submits it, so whatever
// filters are in the form come along.
//
//   <form data-controller="path-switch"
//         data-path-switch-template-value="/admin/inventory/ingredients/__ID__/adjustments">
//     <div data-action="searchable-select:change->path-switch#go"> … </div>
export default class extends Controller {
  static values = { template: String }

  go(event) {
    const id = event.detail?.value
    if (!id) return

    this.element.action = this.templateValue.replace("__ID__", encodeURIComponent(id))
    this.element.requestSubmit()
  }
}
