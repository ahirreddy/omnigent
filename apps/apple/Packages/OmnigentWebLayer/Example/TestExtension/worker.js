// Uses the APIs extensions commonly need and reports what each one returned.
let webRequests = 0;
chrome.webRequest.onBeforeRequest.addListener(() => { webRequests += 1; }, { urls: ["<all_urls>"] });

chrome.runtime.onInstalled.addListener(async () => {
  await chrome.storage.local.set({ installed: true });
  await chrome.alarms.create("test-alarm", { delayInMinutes: 0.05 });
  await chrome.declarativeNetRequest.updateSessionRules({
    removeRuleIds: [1],
    addRules: [{
      id: 1,
      priority: 1,
      action: {
        type: "modifyHeaders",
        requestHeaders: [{ header: "X-Test-Extension", operation: "set", value: "on" }],
      },
      condition: { urlFilter: "/echo-headers", resourceTypes: ["xmlhttprequest"] },
    }],
  });
});

chrome.alarms.onAlarm.addListener(async (alarm) => {
  await chrome.storage.local.set({ alarm: alarm.name });
});

chrome.commands.onCommand.addListener(async (command) => {
  await chrome.storage.local.set({ command });
});

async function settle(promise) {
  try {
    return await promise;
  } catch (error) {
    return "error: " + error.message;
  }
}

chrome.runtime.onMessage.addListener((message, sender, sendResponse) => {
  if (message.kind !== "probe") return false;
  const tabId = sender.tab ? sender.tab.id : null;
  (async () => ({
    storage: await settle(chrome.storage.local.get()),
    tabId,
    tabsQuery: await settle(chrome.tabs.query({}).then((tabs) => tabs.length)),
    tabsSendMessage: tabId === null ? null : await settle(chrome.tabs.sendMessage(tabId, { kind: "ping" }, { frameId: 0 })),
    executeScript: tabId === null ? null : await settle(
      chrome.scripting.executeScript({ target: { tabId }, func: () => document.title })
        .then((results) => results[0].result)),
    webRequests,
  }))().then(sendResponse);
  return true;
});
