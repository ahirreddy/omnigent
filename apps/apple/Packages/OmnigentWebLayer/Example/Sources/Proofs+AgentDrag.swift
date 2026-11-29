internal import Foundation
internal import OmnigentWebLayer

extension Proofs {
  /// Checks HTML data transfer and a plain pointer gesture in a hidden Chromium page.
  func agentDrag() async throws {
    let profile = model.session.makeEphemeralProfile(label: "agent-drag")
    defer { profile.close() }
    let page = Self.page(
      """
        <!doctype html><title>Drag fixture</title>
        <style>div {display:inline-block; width:100px; height:60px; user-select:none}</style>
        <div id="source" draggable="true">source</div><div id="dest">target</div><div id="plain">pointer</div>
        <script>
        const source=document.querySelector('#source'),dest=document.querySelector('#dest'),plain=document.querySelector('#plain');
        source.ondragstart=event=>event.dataTransfer.setData('text/plain','sample');
        dest.ondragover=event=>event.preventDefault();
        dest.ondrop=event=>{event.preventDefault(); document.body.dataset.drop=event.dataTransfer.getData('text/plain')+':'+event.isTrusted;};
        plain.onpointerdown=event=>{plain.setPointerCapture(event.pointerId);};
        plain.onpointerup=event=>{document.body.dataset.pointer=String(event.isTrusted);};
        </script>
      """)
    let view = profile.makeWebView(initialURL: page)
    view.rendersOffscreen = true
    try await waitForLoad(view, title: "Drag fixture")
    let target = try await center(of: "#dest", in: view)
    let html = try await view.agentDrag(from: center(of: "#source", in: view), to: target) {
      try await self.center(of: "#dest", in: view)
    }
    let dropped = try await view.evaluateJavaScript("document.body.dataset.drop")
    guard html, dropped == .string("sample:true") else {
      throw ProofFailure(
        "Chromium did not deliver the page's trusted HTML drop (\(html), \(dropped)).")
    }
    let pointer = try await view.agentDrag(from: center(of: "#plain", in: view), to: target) {
      try await self.center(of: "#dest", in: view)
    }
    let released = try await view.evaluateJavaScript("document.body.dataset.pointer")
    guard !pointer, released == .string("true") else {
      throw ProofFailure("Chromium did not finish the plain pointer drag.")
    }
  }
}
