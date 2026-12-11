import { loadSettings, normalizeServer, request, saveSettings } from "./stash.js"

const form = document.getElementById("settings")
const serverInput = document.getElementById("server")
const keyInput = document.getElementById("key")
const status = document.getElementById("status")

function setStatus(text, kind = "") {
  status.textContent = text
  status.className = kind
}

loadSettings().then(({ server, key }) => {
  serverInput.value = server
  keyInput.value = key
})

form.addEventListener("submit", async (event) => {
  event.preventDefault()

  let server
  try {
    server = normalizeServer(serverInput.value)
  } catch (_e) {
    return setStatus("That address doesn't look right.", "error")
  }
  serverInput.value = server
  const settings = { server, key: keyInput.value.trim() }

  // localhost is allowed up front; any other address needs the user's OK.
  const local = ["localhost", "127.0.0.1"].includes(new URL(server).hostname)
  if (!local) {
    const granted = await chrome.permissions.request({ origins: [`${server}/*`] })
    if (!granted) return setStatus(`The extension needs permission to reach ${server}.`, "error")
  }

  await saveSettings(settings)
  setStatus("Checking…")

  try {
    await request("/api/ping", { settings })
    setStatus("Connected.", "ok")
  } catch (error) {
    setStatus(`Saved, but: ${error.message}`, "error")
  }
})
