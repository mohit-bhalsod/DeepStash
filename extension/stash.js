// Talking to Stash: shared by the background worker and the options page.

export const DEFAULT_SERVER = "http://localhost:4000"

// The key stays on this computer (storage.local, not synced to other devices).
export async function loadSettings() {
  const { server, key } = await chrome.storage.local.get(["server", "key"])
  return { server: server || DEFAULT_SERVER, key: key || "" }
}

export async function saveSettings({ server, key }) {
  await chrome.storage.local.set({ server, key })
}

// "localhost:4000/" -> "http://localhost:4000"
export function normalizeServer(input) {
  let value = (input || "").trim() || DEFAULT_SERVER
  if (!/^https?:\/\//i.test(value)) value = "http://" + value
  return new URL(value).origin
}

export class StashError extends Error {}

export async function request(path, { method = "GET", body, settings } = {}) {
  const { server, key } = settings || (await loadSettings())
  if (!key) throw new StashError("Add your access key in the extension options first.")

  let response
  try {
    response = await fetch(new URL(path, server), {
      method,
      headers: {
        accept: "application/json",
        authorization: `Bearer ${key}`,
        ...(body ? { "content-type": "application/json" } : {}),
      },
      body: body ? JSON.stringify(body) : undefined,
    })
  } catch (_e) {
    throw new StashError(`Can't reach Stash at ${server}. Is it running?`)
  }

  const data = await response.json().catch(() => ({}))
  if (response.status === 401) throw new StashError("Stash didn't accept the access key.")
  if (!response.ok) throw new StashError(data.error || `Stash answered ${response.status}.`)
  return data
}
