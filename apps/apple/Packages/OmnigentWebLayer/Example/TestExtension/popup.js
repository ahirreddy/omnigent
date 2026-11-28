// Shows the extension's storage through chrome.storage. The popup also records that it opened,
// which the proof reads back from the options page.
(async () => {
  if (document.title.includes("Popup")) {
    await chrome.storage.local.set({ popupOpened: true });
  }
  const stored = await chrome.storage.local.get();
  document.getElementById("state").textContent = JSON.stringify(stored);
  document.body.dataset.ready = "1";
})();
