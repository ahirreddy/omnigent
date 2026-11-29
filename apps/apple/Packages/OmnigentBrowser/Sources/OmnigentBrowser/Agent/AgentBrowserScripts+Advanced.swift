extension AgentBrowserScripts {
  /// Measure both elements in the same layout, after scrolling, so the press lands on the source.
  static func dragPoints(from: AgentElementTarget, to: AgentElementTarget) throws(BrowserError)
    -> String
  {
    try guarded(
      """
      const source = (() => { \(findElement(from)) return el; })();
      const dest = (() => { \(findElement(to)) return el; })();
      dest.scrollIntoView({block:'nearest', inline:'nearest'});
      source.scrollIntoView({block:'nearest', inline:'nearest'});
      function center(node) {
        const rect = node.getBoundingClientRect(), x = rect.x + rect.width / 2, y = rect.y + rect.height / 2;
        if (!rect.width || !rect.height || !node.contains(document.elementFromPoint(x,y)))
          throw new Error('Both drag elements must be visible and uncovered.');
        return [x,y];
      }
      const [startX,startY] = center(source), [endX,endY] = center(dest);
      return JSON.stringify({startX,startY,endX,endY});
      """)
  }

  static func dropPoint(_ target: AgentElementTarget) throws(BrowserError) -> String {
    try guarded(
      """
      \(findElement(target))
      const rect = el.getBoundingClientRect(), x = rect.x + rect.width / 2, y = rect.y + rect.height / 2;
      if (!rect.width || !rect.height || !el.contains(document.elementFromPoint(x, y)))
        throw new Error('The drop target moved off screen or became covered.');
      return JSON.stringify({centerX:x, centerY:y});
      """)
  }

  static func setFieldValue(_ target: AgentElementTarget, text: String) throws(BrowserError)
    -> String
  {
    try guarded(
      findElement(target) + """
        if (el.disabled || el.readOnly) throw new Error('The field is not editable.');
        const text = \(literal(text)), previous = el.value;
        el.value = text;
        if (el.value !== text) { el.value = previous; throw new Error('The field did not accept that value.'); }
        for (const name of ['input','change']) el.dispatchEvent(new Event(name, {bubbles:true}));
        return JSON.stringify({value:el.value,hasValue:true});
        """)
  }

  /// Native selects use their DOM selection API and notify the page after all values validate.
  static func select(_ target: AgentElementTarget, values: [String]) throws(BrowserError) -> String
  {
    try guarded(
      findElement(target) + """
        if (el.tagName !== 'SELECT' || el.disabled) throw new Error('Expected an enabled native select.');
        const values = \(jsonText(values, of: "select values")), options = [...el.options];
        if (!el.multiple && values.length > 1) throw new Error('This select accepts one value.');
        const chosen = values.map(value => {
          const opt = options.find(o => o.value === value) || options.find(o => o.label.trim() === value);
          if (!opt || opt.disabled || opt.parentElement?.closest('optgroup[disabled]'))
            throw new Error('No enabled option matches ' + value);
          return opt;
        });
        for (const option of options) option.selected = chosen.includes(option);
        for (const name of ['input','change']) el.dispatchEvent(new Event(name,{bubbles:true}));
        return JSON.stringify({selected:[...el.selectedOptions].map(option => option.value)});
        """)
  }

  static func checkState(_ target: AgentElementTarget) throws(BrowserError) -> String {
    try guarded(
      findElement(target) + """
        const node = el.closest('label')?.control || el.closest('[role=checkbox],[role=radio],[role=switch],input') || el;
        const native = node.tagName === 'INPUT' && ['checkbox','radio'].includes(node.type);
        if (!native && !['checkbox','radio','switch'].includes(node.getAttribute('role')))
          throw new Error('Expected a checkbox, radio button or switch.');
        if (node.disabled || node.getAttribute('aria-disabled') === 'true') throw new Error('The control is disabled.');
        return JSON.stringify({checked:native ? node.checked : node.getAttribute('aria-checked') === 'true',
          radio: native ? node.type === 'radio' : node.getAttribute('role') === 'radio'});
        """)
  }

  static func scrollState(_ target: AgentElementTarget?, direction: AdvancedBrowserAction.Direction)
    throws(BrowserError) -> String
  {
    let start: String
    if let target {
      start = try findElement(target)
    } else {
      start = "const el = document.scrollingElement;"
    }
    let vertical = direction == .upwards || direction == .down
    let forward = direction == .right || direction == .down
    return guarded(
      start + """
        const vertical = \(vertical), root = document.scrollingElement;
        function scrollable(node) {
          const style = getComputedStyle(node), overflow = vertical ? style.overflowY : style.overflowX;
          return /(auto|scroll|overlay)/.test(overflow) && (vertical ? node.scrollHeight > node.clientHeight : node.scrollWidth > node.clientWidth);
        }
        let node = el;
        while (node && node !== root && !scrollable(node)) node = node.parentElement;
        node ||= root;
        const size = vertical ? node.clientHeight : node.clientWidth;
        const max = (vertical ? node.scrollHeight : node.scrollWidth) - size;
        const rtl = !vertical && getComputedStyle(node).direction === 'rtl', pos = vertical ? node.scrollTop : node.scrollLeft;
        const rect = el.getBoundingClientRect(), x = el === root ? innerWidth / 2 : rect.x + rect.width / 2;
        const y = el === root ? innerHeight / 2 : rect.y + rect.height / 2;
        return JSON.stringify({centerX:x,centerY:y,left:node.scrollLeft,top:node.scrollTop,extent:size,container:node === root ? 'page' : node.tagName.toLowerCase(),
          atEnd:\(forward) ? pos >= (rtl ? 0 : max) - 1 : pos <= (rtl ? -max : 0) + 1});
        """)
  }
}
