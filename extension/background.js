import { request, StashError } from "./stash.js"

const TITLE = "Save page to Stash"

chrome.runtime.onInstalled.addListener(({ reason }) => {
  chrome.contextMenus.removeAll(() => {
    chrome.contextMenus.create({ id: "page", title: "Save page to Stash", contexts: ["page"] })
    chrome.contextMenus.create({ id: "link", title: "Save link to Stash", contexts: ["link"] })
    chrome.contextMenus.create({
      id: "selection",
      title: "Save selection to Stash as a note",
      contexts: ["selection"],
    })
  })

  if (reason === "install") chrome.runtime.openOptionsPage()
})

// Toolbar button, and its keyboard shortcut (Alt+Shift+S)
chrome.action.onClicked.addListener((tab) => savePage(tab))

chrome.contextMenus.onClicked.addListener((info, tab) => {
  switch (info.menuItemId) {
    case "page":
      return savePage(tab)
    case "link":
      return save(tab, { url: info.linkUrl })
    case "selection":
      return save(tab, { text: selectionNote(info.selectionText, tab) })
  }
})

function savePage(tab) {
  if (!/^https?:/i.test(tab.url || "")) {
    return show(tab, false, "Only web pages can be saved.")
  }
  return save(tab, { url: tab.url, title: tab.title })
}

// The selected text, then where it came from.
function selectionNote(text, tab) {
  const source = tab && /^https?:/i.test(tab.url || "") ? `\n\nFrom ${tab.title || tab.url}\n${tab.url}` : ""
  return text.trim() + source
}

async function save(tab, body) {
  await chrome.action.setBadgeText({ text: "…", tabId: tab.id })
  try {
    const data = await request("/api/items", { method: "POST", body })
    const title = data.item.title || data.item.url || "it"
    await show(tab, true, data.duplicate ? `Already in Stash: ${title}` : `Saved to Stash: ${title}`)
  } catch (error) {
    const message = error instanceof StashError ? error.message : `Couldn't save: ${error.message}`
    await show(tab, false, message)
    if (/access key/.test(message)) chrome.runtime.openOptionsPage()
  }
}

// A check or a ! on the toolbar button; hovering it shows what happened.
async function show(tab, ok, message) {
  const tabId = tab.id
  await chrome.action.setBadgeBackgroundColor({ color: ok ? "#16a34a" : "#dc2626", tabId })
  await chrome.action.setBadgeText({ text: ok ? "✓" : "!", tabId })
  await chrome.action.setTitle({ title: message, tabId })

  setTimeout(() => {
    chrome.action.setBadgeText({ text: "", tabId }).catch(() => {})
    chrome.action.setTitle({ title: TITLE, tabId }).catch(() => {})
  }, ok ? 2500 : 8000)
}
