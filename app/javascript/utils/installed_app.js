// What the install banners need to know about this device (staff app:
// push_notifications_controller.js, online menu: menu_install_controller.js).

// Opened from the home screen, not in a browser tab.
export function isStandalone() {
  return window.matchMedia("(display-mode: standalone)").matches || window.navigator.standalone === true
}

export function isIOS() {
  const ua = window.navigator.userAgent
  return /iPhone|iPad|iPod/.test(ua) || (window.navigator.platform === "MacIntel" && window.navigator.maxTouchPoints > 1)
}

export function isPhone() {
  return window.matchMedia("(pointer: coarse)").matches
}

// Safari itself: other iPhone browsers and the ones inside Instagram, Facebook
// and TikTok keep "Add to Home Screen" elsewhere or do not have it.
export function isIOSSafari() {
  const ua = window.navigator.userAgent
  return isIOS() && /Version\/.*Safari\//.test(ua) &&
    !/CriOS|FxiOS|EdgiOS|OPiOS|OPT\/|GSA\/|DuckDuckGo|YaBrowser|Instagram|FBAN|FBAV|FB_IAB|TikTok|musical_ly|Bytedance|Snapchat|Line\//i.test(ua)
}
