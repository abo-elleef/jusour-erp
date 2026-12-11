import { Controller } from "@hotwired/stimulus"

// Installing Jusour on a phone and push notifications for this device.
//
// In the admin layout (auto: true) it shows at most one small banner at the
// bottom:
//   - On a phone that has not installed Jusour: Android gets an Install button
//     (the browser's own install prompt); iPhone gets "Share, then Add to Home
//     Screen", because Safari lets no page start an install.
//   - Otherwise, where push works and the browser has not been asked yet:
//     "Turn on notifications". The browser only allows that question after a tap.
// "Not now" hides a banner for two weeks on this device.
//
// It also keeps the device registered: when notifications are allowed but the
// server has no record of this device (first time, or after signing out), it
// subscribes and saves it without asking again.
//
// On the notifications page (auto: false) the same controller drives the
// on / off switch for this device.
//
// The push itself arrives in public/service-worker.js.
const DISMISS_MS = 14 * 24 * 60 * 60 * 1000
const ACTIVE_KEY = "push-active"

function isStandalone() {
  return window.matchMedia("(display-mode: standalone)").matches || window.navigator.standalone === true
}

function isIOS() {
  const ua = window.navigator.userAgent
  return /iPhone|iPad|iPod/.test(ua) || (window.navigator.platform === "MacIntel" && window.navigator.maxTouchPoints > 1)
}

function isPhone() {
  return window.matchMedia("(pointer: coarse)").matches
}

function pushSupported() {
  return "serviceWorker" in navigator && "PushManager" in window && "Notification" in window
}

function dismissedRecently(kind) {
  try {
    const at = Number(window.localStorage.getItem(`push-banner:${kind}`))
    return at > 0 && Date.now() - at < DISMISS_MS
  } catch (_e) {
    return false
  }
}

function base64UrlToBytes(value) {
  const padded = (value + "=".repeat((4 - (value.length % 4)) % 4)).replace(/-/g, "+").replace(/_/g, "/")
  const raw = window.atob(padded)
  return Uint8Array.from(raw, (c) => c.charCodeAt(0))
}

function sameKey(buffer, bytes) {
  if (!buffer) return false
  const a = new Uint8Array(buffer)
  return a.length === bytes.length && a.every((v, i) => v === bytes[i])
}

export default class extends Controller {
  static targets = ["install", "iosGuide", "notify", "on", "off", "blocked", "installFirst"]
  static values = { publicKey: String, url: String, registered: Boolean, auto: Boolean }

  connect() {
    this.refresh = this.refresh.bind(this)
    this.pushChanged = this.pushChanged.bind(this)
    window.addEventListener("jusour:installable", this.refresh)
    window.addEventListener("jusour:push-changed", this.pushChanged)
    if (this.autoValue) this.keepRegistered()
    this.refresh()
  }

  disconnect() {
    window.removeEventListener("jusour:installable", this.refresh)
    window.removeEventListener("jusour:push-changed", this.pushChanged)
  }

  // The banner and the switch on the notifications page are separate
  // controllers; whichever turned push on or off tells the other.
  pushChanged(event) {
    this.registeredValue = event.detail.on
    this.refresh()
  }

  // Push needs the server's public key (unset when push is not configured);
  // the install banner does not.
  pushReady() {
    return Boolean(this.publicKeyValue) && pushSupported()
  }

  refresh() {
    this.hideAll()
    if (this.autoValue) this.chooseBanner()
    else this.showSwitch()
  }

  chooseBanner() {
    if (isPhone() && !isStandalone() && !dismissedRecently("install")) {
      if (window.jusourInstallPrompt) return this.show("install")
      if (isIOS()) return this.show("iosGuide")
    }
    if (this.pushReady() && Notification.permission === "default" && !dismissedRecently("notify")) {
      this.show("notify")
    }
  }

  showSwitch() {
    if (!this.pushReady()) {
      if (isIOS() && !isStandalone()) this.show("installFirst")
      return
    }
    if (Notification.permission === "denied") return this.show("blocked")
    this.show(Notification.permission === "granted" && this.registeredValue ? "on" : "off")
  }

  // Allowed earlier (or on another visit) but this device is not saved for the
  // signed-in user: save it quietly.
  async keepRegistered() {
    if (!this.pushReady() || Notification.permission !== "granted" || this.registeredValue) return
    try {
      await this.subscribe()
    } catch (_e) {
      // Tried again on the next page.
    }
  }

  async turnOn() {
    if (!this.pushReady()) return
    const permission = await Notification.requestPermission()
    if (permission === "granted") {
      try {
        await this.subscribe()
      } catch (_e) {
        // The switch keeps showing "turn on"; nothing was saved.
      }
    } else if (this.autoValue) {
      this.remember("notify")
    }
    this.refresh()
  }

  async turnOff() {
    try {
      const registration = await navigator.serviceWorker.ready
      const subscription = await registration.pushManager.getSubscription()
      await fetch(this.urlValue, {
        method: "DELETE",
        headers: this.headers(),
        body: JSON.stringify({ endpoint: subscription?.endpoint }),
        credentials: "same-origin"
      })
      await subscription?.unsubscribe()
    } catch (_e) {
      // Already gone.
    }
    this.setActive(false)
    window.dispatchEvent(new CustomEvent("jusour:push-changed", { detail: { on: false } }))
  }

  async install() {
    const prompt = window.jusourInstallPrompt
    if (!prompt) return
    window.jusourInstallPrompt = null
    prompt.prompt()
    try {
      await prompt.userChoice
    } catch (_e) {
      // Closed.
    }
    this.hideAll()
  }

  dismiss(event) {
    this.remember(event.params.kind)
    this.hideAll()
  }

  async subscribe() {
    const registration = await navigator.serviceWorker.ready
    const key = base64UrlToBytes(this.publicKeyValue)
    let subscription = await registration.pushManager.getSubscription()
    // Made with other keys (they changed): the push service would refuse it.
    if (subscription && !sameKey(subscription.options?.applicationServerKey, key)) {
      await subscription.unsubscribe()
      subscription = null
    }
    subscription ||= await registration.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: key })

    const response = await fetch(this.urlValue, {
      method: "POST",
      headers: this.headers(),
      body: JSON.stringify(subscription.toJSON()),
      credentials: "same-origin"
    })
    if (!response.ok) throw new Error(`push subscription not saved (${response.status})`)

    this.setActive(true)
    window.dispatchEvent(new CustomEvent("jusour:push-changed", { detail: { on: true } }))
  }

  headers() {
    return {
      "Content-Type": "application/json",
      Accept: "application/json",
      "X-CSRF-Token": document.querySelector("meta[name='csrf-token']")?.content || ""
    }
  }

  // Read by notification_popups_controller.js: when pushes reach this device,
  // the service worker shows them, so the page does not show its own as well.
  setActive(on) {
    try {
      if (on) window.localStorage.setItem(ACTIVE_KEY, "1")
      else window.localStorage.removeItem(ACTIVE_KEY)
    } catch (_e) {
      // Storage blocked.
    }
  }

  remember(kind) {
    try {
      window.localStorage.setItem(`push-banner:${kind}`, String(Date.now()))
    } catch (_e) {
      // Storage blocked: it shows again next time.
    }
  }

  show(name) {
    const target = this.targetFor(name)
    target?.classList.remove("hidden")
  }

  hideAll() {
    ["install", "iosGuide", "notify", "on", "off", "blocked", "installFirst"].forEach((name) => {
      this.targetFor(name)?.classList.add("hidden")
    })
  }

  targetFor(name) {
    const has = `has${name.charAt(0).toUpperCase()}${name.slice(1)}Target`
    return this[has] ? this[`${name}Target`] : null
  }
}
