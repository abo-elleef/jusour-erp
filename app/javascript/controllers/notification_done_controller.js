import { Controller } from "@hotwired/stimulus"

// A notifications-list row just marked done or back to not done
// (Admin::NotificationsController#mark_read / #mark_unread re-render it). A short
// flash (green for done, amber for undone) so the change is felt; when the row
// no longer fits the view (done on Unread, undone on Done) it fades away.
export default class extends Controller {
  static values = { remove: Boolean, undone: Boolean }

  connect() {
    const row = this.element
    row.style.transition = "background-color 0.4s ease"
    row.style.backgroundColor = this.undoneValue ? "rgb(254 243 199)" : "rgb(209 250 229)" // amber-100 / emerald-100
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
