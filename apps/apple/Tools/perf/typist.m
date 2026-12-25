// In-process composer typist injected via DYLD_INSERT_LIBRARIES (triggered by SIGUSR1).
#import <AppKit/AppKit.h>

static NSWindow *target_window(void) {
  if (NSApp.keyWindow) return NSApp.keyWindow;
  for (NSWindow *w in NSApp.orderedWindows) {
    if (w.isVisible && w.canBecomeKeyWindow) return w;
  }
  return nil;
}

static void post_key(NSString *chars, unsigned short code, NSEventModifierFlags flags) {
  NSWindow *w = target_window();
  NSEventType types[2] = {NSEventTypeKeyDown, NSEventTypeKeyUp};
  for (int i = 0; i < 2; i++) {
    [NSApp postEvent:[NSEvent keyEventWithType:types[i]
                                      location:NSZeroPoint
                                 modifierFlags:flags
                                     timestamp:NSProcessInfo.processInfo.systemUptime
                                  windowNumber:w.windowNumber
                                       context:nil
                                    characters:chars
                   charactersIgnoringModifiers:chars.lowercaseString
                                     isARepeat:NO
                                       keyCode:code]
             atStart:NO];
  }
}

static NSTextView *lowest_editor(NSView *view, NSTextView *best) {
  if ([view isKindOfClass:NSTextView.class] && ((NSTextView *)view).isEditable &&
      !((NSTextView *)view).isFieldEditor && view.window && !view.isHiddenOrHasHiddenAncestor) {
    NSRect frame = [view convertRect:view.bounds toView:nil];
    if (!best || NSMinY(frame) < NSMinY([best convertRect:best.bounds toView:nil])) {
      best = (NSTextView *)view;
    }
  }
  for (NSView *child in view.subviews) best = lowest_editor(child, best);
  return best;
}

static void type_burst(void) {
  const char *setting = getenv("OMNIGENT_TYPE_COUNT");
  int count = setting ? atoi(setting) : 20;
  [NSApp activateIgnoringOtherApps:YES];
  NSWindow *w = target_window();
  [w makeKeyAndOrderFront:nil];
  NSTextView *composer = lowest_editor(w.contentView.superview, nil);
  if (!composer) return NSLog(@"typist: no editable text view in the window");
  [w makeFirstResponder:composer];
  for (int i = 0; i < 2 * count; i++) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(300 + 80 * i) * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
                     if (i < count) post_key([NSString stringWithFormat:@"%c", 'a' + i % 26], 0, 0);
                     else post_key(@"\x7f", 51, 0);
                   });
  }
}

__attribute__((constructor)) static void start_typist(void) {
  signal(SIGUSR1, SIG_IGN);
  dispatch_source_t src =
      dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGUSR1, 0, dispatch_get_main_queue());
  dispatch_source_set_event_handler(src, ^{ type_burst(); });
  dispatch_resume(src);
  CFBridgingRetain(src);
}
