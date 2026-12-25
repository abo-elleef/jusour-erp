// A one-time code for one checkout, sent with the order so the server can tell a
// retry from a new order. If the reply is lost (the phone changed networks), the
// customer sends the same thing again with the same code and gets the order that
// already arrived. Anything changed in the checkout makes a new code, so a
// corrected order is never mistaken for the first one.
//
// Kept in localStorage, because a customer often reloads the page before trying
// again. `memory` holds it when storage is blocked.
const memory = {}

export function submissionKeyFor(storageKey, contents) {
  const print = JSON.stringify(contents)
  const saved = read(storageKey)
  if (saved?.print === print && saved.key) return saved.key

  const entry = { print, key: randomKey() }
  memory[storageKey] = entry
  try { window.localStorage.setItem(storageKey, JSON.stringify(entry)) } catch { /* kept in memory */ }
  return entry.key
}

export function clearSubmissionKey(storageKey) {
  delete memory[storageKey]
  try { window.localStorage.removeItem(storageKey) } catch { /* nothing was saved */ }
}

function read(storageKey) {
  if (memory[storageKey]) return memory[storageKey]
  try { return JSON.parse(window.localStorage.getItem(storageKey) || "null") } catch { return null }
}

// Not crypto.randomUUID: it is missing on plain http (a phone on the local network).
function randomKey() {
  return Array.from(crypto.getRandomValues(new Uint8Array(16)), (byte) => byte.toString(16).padStart(2, "0")).join("")
}
