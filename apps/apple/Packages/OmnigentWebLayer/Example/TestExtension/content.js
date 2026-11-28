// Marks the page so the proof can see the script ran, then reports the worker's answers.
const where = window === window.top ? "top" : "frame";
document.documentElement.dataset.testExtension = "injected:" + where;
if (where === "top") {
  const banner = document.createElement("div");
  banner.id = "test-extension-banner";
  banner.textContent = "Omnigent test extension ran here";
  banner.style.cssText =
    "position:fixed;top:0;left:0;right:0;padding:8px;background:#2a7;color:#fff;font:16px system-ui;z-index:99999";
  document.body.appendChild(banner);
  window.addEventListener("message", (event) => {
    if (event.data && event.data.testExtensionFrame) {
      const frames = document.documentElement.dataset.testExtensionFrames || "";
      document.documentElement.dataset.testExtensionFrames = (frames + " " + event.data.testExtensionFrame).trim();
    }
  });
} else {
  window.top.postMessage({ testExtensionFrame: location.origin }, "*");
}
chrome.runtime.onMessage.addListener((message, sender, sendResponse) => {
  if (message.kind === "ping") sendResponse("pong from " + where);
});
if (where === "top") {
  chrome.runtime.sendMessage({ kind: "probe" }).then(
    (reply) => { document.documentElement.dataset.testExtensionWorker = JSON.stringify(reply); },
    (error) => { document.documentElement.dataset.testExtensionWorker = "error: " + error.message; });
}
