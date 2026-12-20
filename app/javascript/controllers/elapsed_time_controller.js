import { Controller } from "@hotwired/stimulus"

// Keeps "12 min" current on a screen nobody reloads. The server renders the first
// value; the wording comes in as templates so it stays translated. Same rounding
// as OrderStagesHelper#stage_duration.
export default class extends Controller {
  static values = { start: String, under: String, minutes: String, hours: String }

  connect() {
    this.render()
    this.timer = setInterval(() => this.render(), 15000)
  }

  disconnect() {
    clearInterval(this.timer)
  }

  render() {
    const seconds = (Date.now() - Date.parse(this.startValue)) / 1000
    if (Number.isNaN(seconds)) return

    const total = Math.round(seconds / 60)
    const hours = Math.floor(total / 60)
    let text = this.underValue
    if (seconds >= 60) {
      const template = hours > 0 ? this.hoursValue : this.minutesValue
      text = template.replace("{h}", hours).replace("{m}", total % 60)
    }
    if (this.element.textContent !== text) this.element.textContent = text
  }
}
