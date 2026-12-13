#!/usr/bin/env node
// Checks the 80mm browser prints without paper. Signs in to a running local
// server, opens each print page in headless Chrome and saves two PDFs:
//
//   ideal   — a printer that accepts the page's own @page size (what a customer
//             gets with Paper size = roll, Margins = None, no headers).
//   driver  — the page laid on the driver's own paper (80 x 297 mm) with
//             Chrome's default margins and its date/URL headers: what a customer
//             got when Chrome ignored our page size (Dec 2026 photos).
//
// Each PDF is turned into a 203 dpi image (8 dots/mm, a thermal head) and the
// outer 4 mm on each side is checked for ink: an 80mm printer cannot print
// there, so anything in that strip is cut off on paper.
//
// No dependencies: Node 22 (built-in WebSocket), Google Chrome, pdftoppm and
// ImageMagick (`magick`).
//
// Usage:
//   PRINT_CHECK_EMAIL=… PRINT_CHECK_PASSWORD=… \
//     node script/thermal_print_check.mjs http://localhost:3019 \
//       /admin/sales/customer_invoices/<id>/print?size=80mm …
//
// Output goes to tmp/print_check/<timestamp>/ (PDF + PNG per page and mode).
// Exits 1 when any page has ink in the unprintable strip.

import { spawn, execFileSync } from "node:child_process"
import { mkdirSync, writeFileSync, mkdtempSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"

const CHROME = process.env.CHROME_BIN || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
const PORT = 9333 + Math.floor(Math.random() * 500)
const DPI = 203
const MM_PER_IN = 25.4
const ROLL_MM = 80
const UNPRINTABLE_MM = 4 // each side of an 80mm roll; the head prints 72mm

const [base, ...paths] = process.argv.slice(2)
const email = process.env.PRINT_CHECK_EMAIL
const password = process.env.PRINT_CHECK_PASSWORD
if (!base || paths.length === 0 || !email || !password) {
  console.error("usage: PRINT_CHECK_EMAIL=… PRINT_CHECK_PASSWORD=… node script/thermal_print_check.mjs <base-url> <print-path>…")
  process.exit(2)
}

const outDir = join("tmp", "print_check", new Date().toISOString().replace(/[:.]/g, "-"))
mkdirSync(outDir, { recursive: true })

const sleep = (ms) => new Promise((r) => setTimeout(r, ms))

// ── Chrome + DevTools protocol ───────────────────────────────────────────────
const profile = mkdtempSync(join(tmpdir(), "print-check-"))
const chrome = spawn(CHROME, [
  "--headless=new", `--remote-debugging-port=${PORT}`, `--user-data-dir=${profile}`,
  "--no-first-run", "--no-default-browser-check", "--disable-gpu", "about:blank"
], { stdio: "ignore" })

async function devtoolsPage() {
  for (let i = 0; i < 50; i++) {
    try {
      const list = await (await fetch(`http://127.0.0.1:${PORT}/json/list`)).json()
      const page = list.find((t) => t.type === "page")
      if (page) return page.webSocketDebuggerUrl
    } catch { /* not up yet */ }
    await sleep(200)
  }
  throw new Error("Chrome did not start")
}

let ws, nextId = 0
const pending = new Map()
const listeners = []
function send(method, params = {}) {
  const id = ++nextId
  ws.send(JSON.stringify({ id, method, params }))
  return new Promise((resolve, reject) => pending.set(id, { resolve, reject }))
}
function once(method) {
  return new Promise((resolve) => listeners.push({ method, resolve }))
}

async function navigate(url) {
  const loaded = once("Page.loadEventFired")
  await send("Page.navigate", { url })
  await Promise.race([loaded, sleep(15000).then(() => { throw new Error(`timed out loading ${url}`) })])
  await sleep(400) // receipt-length re-measures on load; let images settle
}

async function evaluate(expression) {
  const { result } = await send("Runtime.evaluate", { expression, returnByValue: true, awaitPromise: true })
  return result.value
}

// ── Checks ───────────────────────────────────────────────────────────────────
function toPng(pdfPath) {
  const prefix = pdfPath.replace(/\.pdf$/, "")
  execFileSync("pdftoppm", ["-r", String(DPI), "-png", "-singlefile", "-f", "1", "-l", "1", pdfPath, prefix])
  return `${prefix}.png`
}

// Darkest pixel (0 = black, 1 = white) in a strip of the image.
function darkest(png, x, width) {
  const height = execFileSync("magick", ["identify", "-format", "%h", png]).toString().trim()
  const out = execFileSync("magick", [png, "-crop", `${width}x${height}+${x}+0`, "+repage",
    "-colorspace", "Gray", "-format", "%[fx:minima]", "info:"]).toString().trim()
  return parseFloat(out)
}

function edgeCheck(png) {
  const width = parseInt(execFileSync("magick", ["identify", "-format", "%w", png]).toString(), 10)
  const strip = Math.round((UNPRINTABLE_MM / ROLL_MM) * width)
  const left = darkest(png, 0, strip)
  const right = darkest(png, width - strip, strip)
  // Anything darker than light grey counts as ink.
  return { left: left < 0.8, right: right < 0.8 }
}

function pageCount(pdfBase64) {
  const text = Buffer.from(pdfBase64, "base64").toString("latin1")
  return (text.match(/\/Type\s*\/Page[^s]/g) || []).length
}

// ── Run ──────────────────────────────────────────────────────────────────────
let failed = false
try {
  ws = new WebSocket(await devtoolsPage())
  await new Promise((r) => ws.addEventListener("open", r, { once: true }))
  ws.addEventListener("message", (event) => {
    const msg = JSON.parse(event.data)
    if (msg.id && pending.has(msg.id)) {
      const { resolve, reject } = pending.get(msg.id)
      pending.delete(msg.id)
      msg.error ? reject(new Error(`${msg.error.message}`)) : resolve(msg.result)
    } else if (msg.method) {
      for (let i = listeners.length - 1; i >= 0; i--) {
        if (listeners[i].method === msg.method) listeners.splice(i, 1)[0].resolve(msg.params)
      }
    }
  })
  await send("Page.enable")
  await send("Runtime.enable")
  // The print pages open the print dialog on load; there is no dialog here.
  await send("Page.addScriptToEvaluateOnNewDocument", { source: "window.print = () => {}" })

  // Sign in through the real form.
  await navigate(new URL("/users/sign_in", base).href)
  // The form submits through Turbo (no full page load): wait for the URL.
  await evaluate(`(() => {
    const f = document.querySelector('form input[type=password]').form
    f.querySelector('input[type=email]').value = ${JSON.stringify(email)}
    f.querySelector('input[type=password]').value = ${JSON.stringify(password)}
    f.requestSubmit()
  })()`)
  let signedIn = false
  for (let i = 0; i < 50 && !signedIn; i++) {
    await sleep(200)
    signedIn = !(await evaluate("location.pathname")).includes("sign_in")
  }
  if (!signedIn) throw new Error("sign-in failed")

  const rows = []
  for (const [index, path] of paths.entries()) {
    await navigate(new URL(path, base).href)
    const title = await evaluate("document.title")
    const measured = await evaluate("document.body.dataset.pageHeightMm || null")
    const name = `${String(index + 1).padStart(2, "0")}-${title.replace(/[^\w-]+/g, "_")}`

    // ideal: the page's own @page rule (size + margin 0), no headers.
    const ideal = await send("Page.printToPDF", { preferCSSPageSize: true, printBackground: true, displayHeaderFooter: false })

    // driver: the CSS page size and margins ignored, as Chrome did with the
    // customer's printer: driver paper, default margins, date/URL headers.
    await evaluate(`(() => {
      const s = document.createElement('style')
      s.textContent = '@page { size: auto; margin: 10mm 6mm; }'
      document.head.appendChild(s)
    })()`)
    const driver = await send("Page.printToPDF", {
      preferCSSPageSize: false, printBackground: true, displayHeaderFooter: true,
      paperWidth: ROLL_MM / MM_PER_IN, paperHeight: 297 / MM_PER_IN,
      marginTop: 10 / MM_PER_IN, marginBottom: 10 / MM_PER_IN, marginLeft: 6 / MM_PER_IN, marginRight: 6 / MM_PER_IN
    })

    for (const [mode, pdf] of [["ideal", ideal], ["driver", driver]]) {
      const pdfPath = join(outDir, `${name}-${mode}.pdf`)
      writeFileSync(pdfPath, Buffer.from(pdf.data, "base64"))
      const png = toPng(pdfPath)
      const edges = edgeCheck(png)
      const clipped = edges.left || edges.right
      if (clipped) failed = true
      rows.push({ page: title, mode, pages: pageCount(pdf.data), measuredMm: mode === "ideal" ? measured : "-",
                  inkInUnprintableStrip: clipped ? `YES (${edges.left ? "left" : ""}${edges.left && edges.right ? "+" : ""}${edges.right ? "right" : ""})` : "no",
                  png })
    }
  }

  console.table(rows)
  console.log(`\nFiles: ${outDir}`)
} catch (error) {
  console.error(error.message)
  failed = true
} finally {
  ws?.close()
  chrome.kill()
}
process.exit(failed ? 1 : 0)
