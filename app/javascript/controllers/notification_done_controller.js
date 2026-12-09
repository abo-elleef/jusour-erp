import { Controller } from "@hotwired/stimulus"

// A notifications-list row just marked done (Admin::NotificationsController#mark_read
// re-renders it ticked). A short green flash so the tick is felt; on the Unread
// view the row then fades and folds away, like a finished to-do.
export default class extends Controller {
  static values = { remove: Boolean }

  connect() {
    const row = this.element
    row.style.transition = "background-color 0.4s ease"
    row.style.backgroundColor = "rgb(209 250 229)" // emerald-100
    window.setTimeout(() => { row.style.backgroundColor = "" }, 600)
    if (!this.removeValue) return

    this.timer = window.setTimeout(() => {
      row.style.transition = "opacity 0.35s ease"
      row.style.opacity = "0"
      window.setTimeout(() => row.remove(), 350)
    }, 900)
  }

  disconnect() {
    window.clearTimeout(this.timer)
  }
}
