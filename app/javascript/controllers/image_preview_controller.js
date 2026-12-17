import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  // Optional: "link" opens the shown picture full size; "saved" holds actions on
  // the saved image, hidden while a newly picked file is shown instead.
  static targets = ["input", "preview", "link", "saved"]

  connect() {
    this.objectUrl = null
    if (this.hasPreviewTarget && this.previewTarget.dataset.existingSrc) {
      this.existingSrc = this.previewTarget.dataset.existingSrc
    }
  }

  disconnect() {
    this.revokeObjectUrl()
  }

  preview() {
    const file = this.inputTarget.files?.[0]
    this.revokeObjectUrl()

    if (!file || !file.type.startsWith("image/")) {
      this.restoreExistingPreview()
      return
    }

    this.objectUrl = URL.createObjectURL(file)
    this.previewTarget.src = this.objectUrl
    this.previewTarget.classList.remove("hidden")
    if (this.hasLinkTarget) this.linkTarget.href = this.objectUrl
    this.savedTargets.forEach((el) => el.classList.add("hidden"))
  }

  restoreExistingPreview() {
    this.savedTargets.forEach((el) => el.classList.remove("hidden"))
    if (this.existingSrc) {
      if (this.hasLinkTarget) this.linkTarget.href = this.existingSrc
      this.previewTarget.src = this.existingSrc
      this.previewTarget.classList.remove("hidden")
      return
    }

    this.previewTarget.classList.add("hidden")
    this.previewTarget.removeAttribute("src")
    if (this.hasLinkTarget) this.linkTarget.removeAttribute("href")
  }

  revokeObjectUrl() {
    if (this.objectUrl) {
      URL.revokeObjectURL(this.objectUrl)
      this.objectUrl = null
    }
  }
}
