import { Controller } from "@hotwired/stimulus"

// Category filter on the online menu (public/menus#show) and the call-center
// order screen. Buttons carry .public-menu-category-btn + data-category; the
// pressed one gets aria-pressed="true", which the markup styles. The online menu
// has two sets (category tiles at the top, sticky pills over the menu) and both
// follow the same choice.
//
// The call-center screen still styles buttons by class, so those get the old
// amber classes as well when they carry data-legacy-highlight.
const ACTIVE_CLASSES = ["bg-amber-100", "text-amber-950", "border-amber-300"]
const INACTIVE_CLASSES = ["bg-stone-50", "text-stone-700", "border-stone-200"]
const OFFERS_INACTIVE = ["bg-white", "text-rose-800", "border-rose-200"]

export default class extends Controller {
  static targets = ["topSellersSection", "offersSection", "menuGrid"]

  connect() {
    this.highlightCategory("all")
  }

  filterCategory(event) {
    const button = event.currentTarget
    const category = button.dataset.category
    document.querySelectorAll(".public-menu-card").forEach((card) => {
      const show = category === "all" || card.dataset.category === category
      card.classList.toggle("hidden", !show)
    })

    // One section per category on the online menu: hide the ones left empty.
    document.querySelectorAll("[data-menu-category]").forEach((section) => {
      const show = category === "all" || section.dataset.menuCategory === category
      section.classList.toggle("hidden", !show)
    })

    // Most popular repeats cards from the full menu, so it shows under "All" only.
    if (this.hasTopSellersSectionTarget) {
      this.topSellersSectionTarget.classList.toggle("hidden", category !== "all")
    }

    if (this.hasOffersSectionTarget) {
      const showOffers = category === "all" || category === "offers"
      this.offersSectionTarget.classList.toggle("hidden", !showOffers)
    }

    if (this.hasMenuGridTarget) {
      const showMenu = category !== "offers"
      this.menuGridTarget.classList.toggle("hidden", !showMenu)
    }

    this.highlightCategory(category)

    // The tiles at the top take the customer down to the menu they picked.
    if (button.dataset.scrollToMenu) {
      document.getElementById("menu")?.scrollIntoView({ behavior: "smooth", block: "start" })
    }
  }

  highlightCategory(category) {
    document.querySelectorAll(".public-menu-category-btn").forEach((btn) => {
      const active = btn.dataset.category === String(category)
      btn.setAttribute("aria-pressed", active ? "true" : "false")
      if (!("legacyHighlight" in btn.dataset)) return

      btn.classList.remove(...ACTIVE_CLASSES, ...INACTIVE_CLASSES, ...OFFERS_INACTIVE)
      if (active) {
        btn.classList.add(...ACTIVE_CLASSES)
      } else if (btn.dataset.category === "offers") {
        btn.classList.add(...OFFERS_INACTIVE)
      } else {
        btn.classList.add(...INACTIVE_CLASSES)
      }
    })
  }
}
