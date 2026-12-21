import { Controller } from "@hotwired/stimulus"

// Live notifications in the admin layout. Cards arrive over the user's own
// Turbo stream (Notifications::Broadcast) and are prepended into the container.
// Each card carries its kind's level (Notifications::Levels): an "alert" card
// rings (a loud chime) and stays until the user opens or closes it; a "popup" card
// plays one soft tone and fades on its own (the timer pauses while the pointer
// is over it).
//
// So a notification is noticed while the user is elsewhere:
//   - Sound. Browsers keep audio muted until the user has clicked or typed on
//     the page, so one AudioContext is kept for the whole page and unlocked on
//     the first click or key press (it survives Turbo visits).
//   - Desktop notification. Once the user turned notifications on
//     (push_notifications_controller.js), a card arriving while this tab is
//     hidden also shows as a system notification (clicking it opens the
//     notification) — unless push reaches this device, in which case the
//     service worker shows it instead and the page stays out of the way.
//   - Tab title. The unread count is put in front of the title, "(3) …", and
//     follows the bell badge as it changes.
// With several admin tabs open, each notification rings and shows on the
// desktop once, not once per tab.
//
// When the live connection drops and comes back (bad Wi-Fi, laptop sleep), the
// bell count is fetched again, since pushes sent meanwhile were lost.
const MAX_VISIBLE = 4
const POPUP_MS = 8000
const BADGE_ID = "notifications-bell-badge"
const TITLE_COUNT = /^\(\d+\+?\)\s/

let audioCtx = null
let unlockBound = false

function audioContext() {
  if (audioCtx) return audioCtx
  const AudioCtx = window.AudioContext || window.webkitAudioContext
  if (AudioCtx) audioCtx = new AudioCtx()
  return audioCtx
}

// First click or key press on the page: unmute audio. (Permission for system
// notifications is asked by the "Turn on notifications" banner instead.)
function bindUnlock() {
  if (unlockBound) return
  unlockBound = true
  const unlock = () => {
    try { audioContext()?.resume() } catch (_e) { /* no audio on this browser */ }
    document.removeEventListener("pointerdown", unlock, true)
    document.removeEventListener("keydown", unlock, true)
  }
  document.addEventListener("pointerdown", unlock, true)
  document.addEventListener("keydown", unlock, true)
}

// Set by push_notifications_controller.js while push reaches this device.
function pushActive() {
  try { return window.localStorage.getItem("push-active") === "1" } catch (_e) { return false }
}

// True for the first tab that claims this notification; other open tabs skip
// the sound and the desktop notification for it.
function claim(id) {
  if (!id) return true
  const key = `notification-popups:${id}`
  try {
    if (window.localStorage.getItem(key)) return false
    window.localStorage.setItem(key, String(Date.now()))
    pruneClaims()
  } catch (_e) {
    // Storage blocked: just ring here.
  }
  return true
}

function pruneClaims() {
  const cutoff = Date.now() - 10 * 60 * 1000
  for (let i = window.localStorage.length - 1; i >= 0; i--) {
    const key = window.localStorage.key(i)
    if (key?.startsWith("notification-popups:") && Number(window.localStorage.getItem(key)) < cutoff) {
      window.localStorage.removeItem(key)
    }
  }
}

export default class extends Controller {
  static targets = ["container", "item"]
  static values = { badgeUrl: String }

  connect() {
    bindUnlock()
    this.watchBadge()

    this.source = this.element.querySelector("turbo-cable-stream-source")
    if (!this.source) return

    this.wasConnected = this.source.hasAttribute("connected")
    this.lostConnection = false
    this.observer = new MutationObserver(() => this.connectionChanged())
    this.observer.observe(this.source, { attributes: true, attributeFilter: ["connected"] })
  }

  disconnect() {
    this.observer?.disconnect()
    this.badgeObserver?.disconnect()
  }

  itemTargetConnected(item) {
    // The same notification can't show twice (e.g. a duplicate delivery).
    const id = item.dataset.notificationId
    const twins = this.itemTargets.filter((other) => other !== item && other.dataset.notificationId === id)
    if (twins.length > 0) { item.remove(); return }

    this.animateIn(item)
    const popup = item.dataset.level === "popup"
    if (popup) this.autoDismiss(item)
    if (claim(id)) {
      this.ring(popup)
      this.showDesktop(item)
    }
    // Newest first; drop the oldest beyond the cap — they stay in the bell list.
    this.itemTargets.slice(MAX_VISIBLE).forEach((old) => old.remove())
  }

  dismiss(event) {
    const item = event.currentTarget.closest("[data-notification-popups-target='item']")
    if (item) this.fadeOut(item)
  }

  // Fades a "popup" card after POPUP_MS; hovering holds it, leaving restarts.
  autoDismiss(item) {
    const start = () => { item._popupTimer = window.setTimeout(() => this.fadeOut(item), POPUP_MS) }
    item.addEventListener("mouseenter", () => window.clearTimeout(item._popupTimer))
    item.addEventListener("mouseleave", start)
    start()
  }

  fadeOut(item) {
    window.clearTimeout(item._popupTimer)
    item.style.transition = "opacity 0.2s ease, transform 0.2s ease"
    item.style.opacity = "0"
    item.style.transform = "translateY(-0.5rem)"
    window.setTimeout(() => item.remove(), 200)
  }

  connectionChanged() {
    const connected = this.source.hasAttribute("connected")
    if (!connected && this.wasConnected) this.lostConnection = true
    if (connected && this.lostConnection) {
      this.lostConnection = false
      this.refreshBadge()
    }
    this.wasConnected = connected
  }

  async refreshBadge() {
    if (!this.hasBadgeUrlValue) return
    try {
      const resp = await fetch(this.badgeUrlValue, {
        headers: { Accept: "text/vnd.turbo-stream.html" },
        credentials: "same-origin"
      })
      if (resp.ok) window.Turbo.renderStreamMessage(await resp.text())
    } catch (_e) {
      // Still offline; the next reconnect tries again.
    }
  }

  // The badge is replaced (not edited) by each push, so watch its parent.
  watchBadge() {
    const badge = document.getElementById(BADGE_ID)
    this.updateTitle()
    if (!badge?.parentElement) return
    this.badgeObserver = new MutationObserver(() => this.updateTitle())
    this.badgeObserver.observe(badge.parentElement, { childList: true, subtree: true, characterData: true })
  }

  updateTitle() {
    const badge = document.getElementById(BADGE_ID)
    const count = badge && !badge.classList.contains("hidden") ? parseInt(badge.textContent, 10) || 0 : 0
    const base = document.title.replace(TITLE_COUNT, "")
    const title = count > 0 ? `(${count > 99 ? "99+" : count}) ${base}` : base
    if (document.title !== title) document.title = title
  }

  showDesktop(item) {
    if (!document.hidden) return
    if (!("Notification" in window) || Notification.permission !== "granted") return
    if (pushActive()) return
    try {
      const note = new Notification(item.dataset.title || "", {
        body: item.dataset.body || "",
        tag: `notification-${item.dataset.notificationId}`,
        icon: document.querySelector("link[rel='apple-touch-icon']")?.href || "/icons/icon-192.png",
        lang: document.documentElement.lang || undefined,
        dir: document.documentElement.dir || "auto"
      })
      note.onclick = () => {
        window.focus()
        note.close()
        if (item.dataset.url) window.Turbo ? window.Turbo.visit(item.dataset.url) : (window.location.href = item.dataset.url)
      }
    } catch (_e) {
      // Some browsers only allow notifications from a service worker; the card still shows.
    }
  }

  animateIn(item) {
    item.style.opacity = "0"
    item.style.transform = "translateY(-0.5rem) scale(0.98)"
    window.requestAnimationFrame(() => {
      item.style.transition = "opacity 0.3s ease, transform 0.3s ease"
      item.style.opacity = "1"
      item.style.transform = "translateY(0) scale(1)"
    })
  }

  // Alert: a loud three-note chime, close to a phone message tone. Popup: one
  // softer note. Several cards arriving together ring once.
  ring(soft = false) {
    const now = Date.now()
    if (this.lastRing && now - this.lastRing < 1500) return
    this.lastRing = now
    try {
      const ctx = audioContext()
      if (!ctx) return
      if (ctx.state === "suspended") ctx.resume()
      const notes = soft
        ? [[0, 880, 0.3, 0.25]]
        : [[0, 988, 0.7, 0.16], [0.16, 1319, 0.7, 0.16], [0.32, 1760, 0.7, 0.35]]
      notes.forEach(([at, freq, volume, length]) => {
        const start = ctx.currentTime + at
        const osc = ctx.createOscillator()
        const gain = ctx.createGain()
        osc.type = "triangle"
        osc.frequency.value = freq
        gain.gain.setValueAtTime(0.0001, start)
        gain.gain.exponentialRampToValueAtTime(volume, start + 0.01)
        gain.gain.exponentialRampToValueAtTime(0.001, start + length)
        osc.connect(gain).connect(ctx.destination)
        osc.start(start)
        osc.stop(start + length + 0.02)
      })
    } catch (_e) {
      // Audio still locked (no click on the page yet); the card still shows.
    }
  }
}
