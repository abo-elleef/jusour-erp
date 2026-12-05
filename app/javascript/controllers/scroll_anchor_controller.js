import { Controller } from "@hotwired/stimulus"

// Keeps the card the user acted on in the same place on screen when a form
// inside a Turbo Frame re-renders it. Put it on the frame, and mark each card
// with data-scroll-anchor and a stable id.
//
// When the card is still in the same place in the list, it stays where it
// was. When it is gone (its last problem was fixed) or was re-sorted
// elsewhere, the card that was below it takes its spot. Either way the user
// stays in the same part of the list, never thrown to the top or to wherever
// the card moved to.
export default class extends Controller {
  connect() {
    this.remember = this.remember.bind(this)
    this.restore = this.restore.bind(this)
    this.element.addEventListener("turbo:submit-start", this.remember)
    this.element.addEventListener("turbo:frame-render", this.restore)
  }

  disconnect() {
    this.element.removeEventListener("turbo:submit-start", this.remember)
    this.element.removeEventListener("turbo:frame-render", this.restore)
  }

  remember(event) {
    const card = event.target.closest("[data-scroll-anchor]")
    if (!card) return

    const cards = [...this.element.querySelectorAll("[data-scroll-anchor]")]
    const index = cards.indexOf(card)
    this.card = card.id
    this.next = cards[index + 1]?.id
    // The cards below it, then the ones above.
    this.candidates = [...cards.slice(index + 1), ...cards.slice(0, index).reverse()].map((el) => el.id)
    this.offset = card.getBoundingClientRect().top
  }

  restore() {
    if (!this.candidates) return

    const { card: clicked, next, candidates, offset } = this
    this.candidates = null

    const place = () => {
      const card = this.inPlace(clicked, next) || candidates.map((id) => document.getElementById(id)).find(Boolean)
      if (!card) return

      const shift = card.getBoundingClientRect().top - offset
      if (Math.abs(shift) > 1) this.scroller(card).scrollTop += shift
    }
    place()
    // Turbo may scroll once more after the frame renders.
    requestAnimationFrame(place)
  }

  // The clicked card, if it is still followed by the same card as before.
  inPlace(id, next) {
    const card = document.getElementById(id)
    if (!card) return null

    const cards = [...this.element.querySelectorAll("[data-scroll-anchor]")]
    return cards[cards.indexOf(card) + 1]?.id === next ? card : null
  }

  scroller(element) {
    for (let el = element.parentElement; el; el = el.parentElement) {
      const overflow = getComputedStyle(el).overflowY
      if ((overflow === "auto" || overflow === "scroll") && el.scrollHeight > el.clientHeight) return el
    }
    return document.scrollingElement
  }
}
