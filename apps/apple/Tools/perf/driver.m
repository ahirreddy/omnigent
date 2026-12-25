// In-process driver, frame logger, and run-loop busy logger injected via DYLD_INSERT_LIBRARIES.
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>

static FILE *frame_log, *busy_log;
static double busy_since, frame_period, last_report;
static CFTimeInterval last_frame;
static int frame_count;

static double wall_ms(void) { return [NSDate date].timeIntervalSince1970 * 1000.0; }

static FILE *open_log(const char *env_var) {
  const char *path = getenv(env_var);
  FILE *f = path ? fopen(path, "a") : NULL;
  if (f) {
    fprintf(f, "# start %.0f\n", wall_ms());
    fflush(f);
  }
  return f;
}

@interface OmnigentFrameLogger : NSObject
- (void)tick:(CADisplayLink *)link;
@end

@implementation OmnigentFrameLogger
- (void)tick:(CADisplayLink *)link {
  CFTimeInterval now = link.timestamp;
  double period = (link.targetTimestamp - link.timestamp) * 1000.0;
  if (period > 0) frame_period = period;
  if (last_frame > 0) {
    double interval = (now - last_frame) * 1000.0;
    frame_count++;
    if (interval >= 1.5 * frame_period) fprintf(frame_log, "%.0f %.1f\n", wall_ms(), interval);
  }
  last_frame = now;
  double wall = wall_ms();
  if (wall - last_report >= 250) {
    fprintf(frame_log, "# frames %.0f %d %.2f\n", wall, frame_count, frame_period);
    fflush(frame_log);
    frame_count = 0;
    last_report = wall;
  }
}
@end

static NSWindow *drive_window(void) {
  if (NSApp.keyWindow) return NSApp.keyWindow;
  for (NSWindow *w in NSApp.orderedWindows) {
    if (w.isVisible && w.canBecomeKeyWindow) return w;
  }
  return nil;
}

static void press(NSString *ch, unsigned short code, NSString *mods) {
  NSEventModifierFlags flags = 0;
  if ([mods containsString:@"c"]) flags |= NSEventModifierFlagCommand;
  if ([mods containsString:@"o"]) flags |= NSEventModifierFlagOption;
  if ([mods containsString:@"t"]) flags |= NSEventModifierFlagControl;
  if ([mods containsString:@"s"]) flags |= NSEventModifierFlagShift;
  NSWindow *w = drive_window();
  NSEventType types[2] = {NSEventTypeKeyDown, NSEventTypeKeyUp};
  for (int i = 0; i < 2; i++) {
    [NSApp postEvent:[NSEvent keyEventWithType:types[i]
                                      location:NSZeroPoint
                                 modifierFlags:flags
                                     timestamp:NSProcessInfo.processInfo.systemUptime
                                  windowNumber:w.windowNumber
                                       context:nil
                                    characters:ch
                   charactersIgnoringModifiers:ch
                                     isARepeat:NO
                                       keyCode:code]
             atStart:NO];
  }
}

static NSScrollView *scroll_view_at(NSWindow *window, double x, double y) {
  NSView *content = window.contentView;
  NSPoint pt = NSMakePoint(NSWidth(content.bounds) * x, NSHeight(content.bounds) * (1 - y));
  NSView *hit = [content.superview hitTest:[content convertPoint:pt toView:content.superview]];
  NSScrollView *tallest = nil;
  for (NSView *v = hit; v; v = v.superview) {
    if (![v isKindOfClass:NSScrollView.class]) continue;
    NSScrollView *sv = (NSScrollView *)v;
    if (!tallest || NSHeight(sv.documentView.frame) > NSHeight(tallest.documentView.frame)) {
      tallest = sv;
    }
  }
  return tallest ?: hit.enclosingScrollView;
}

static void scroll_event(NSScrollView *sv, double dy, int64_t phase, int64_t momentum) {
  CGEventRef wheel =
      CGEventCreateScrollWheelEvent2(NULL, kCGScrollEventUnitPixel, 1, (int32_t)lround(dy), 0, 0);
  CGEventSetIntegerValueField(wheel, kCGScrollWheelEventIsContinuous, 1);
  CGEventSetIntegerValueField(wheel, kCGScrollWheelEventScrollPhase, phase);
  CGEventSetIntegerValueField(wheel, kCGScrollWheelEventMomentumPhase, momentum);
  NSEvent *ev = [NSEvent eventWithCGEvent:wheel];
  CFRelease(wheel);
  [sv scrollWheel:ev];
}

static NSArray<NSArray<NSNumber *> *> *swipe_events(double dy, int steps) {
  NSMutableArray *events = [NSMutableArray array];
  for (int i = 0; i < steps; i++) {
    [events addObject:@[ @(dy), @(i == 0 ? kCGScrollPhaseBegan : kCGScrollPhaseChanged), @0 ]];
  }
  for (double v = dy; fabs(v) >= 0.5; v *= 0.967) {
    [events addObject:@[ @(v), @(kCGScrollPhaseChanged), @0 ]];
  }
  [events addObject:@[ @0, @(kCGScrollPhaseEnded), @0 ]];
  return events;
}

static void count_views(NSView *view, NSCountedSet *classes) {
  [classes addObject:NSStringFromClass(view.class)];
  for (NSView *sub in view.subviews) count_views(sub, classes);
}

static void report_views(NSScrollView *sv) {
  if (!frame_log || !sv.documentView) return;
  NSCountedSet *classes = [NSCountedSet set];
  count_views(sv.documentView, classes);
  NSArray *names = [classes.allObjects sortedArrayUsingComparator:^(id a, id b) {
    return [@([classes countForObject:b]) compare:@([classes countForObject:a])];
  }];
  NSUInteger total = 0;
  for (NSString *n in names) total += [classes countForObject:n];
  fprintf(frame_log, "# views %.0f %lu", wall_ms(), (unsigned long)total);
  for (NSString *n in names) {
    fprintf(frame_log, " %s=%lu", n.UTF8String, (unsigned long)[classes countForObject:n]);
  }
  fprintf(frame_log, "\n");
  fflush(frame_log);
}

static void run_steps(NSArray<NSString *> *lines) {
  double at = 0;
  const double frame = 1000.0 / 60.0;
  void (^after)(double, dispatch_block_t) = ^(double ms, dispatch_block_t block) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(ms * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), block);
  };
  for (NSString *line in lines) {
    NSArray<NSString *> *parts = [line componentsSeparatedByString:@" "];
    NSString *verb = parts.firstObject;
    if ([verb isEqualToString:@"wait"] && parts.count >= 2) {
      at += parts[1].doubleValue;
    } else if ([verb isEqualToString:@"key"] && parts.count >= 2) {
      NSString *ch = parts[1];
      unsigned short code = 0;
      if ([ch isEqualToString:@"esc"]) ch = @"\x1b", code = 53;
      if ([ch isEqualToString:@"del"]) ch = @"\x7f", code = 51;
      NSString *mods = parts.count >= 3 ? parts[2] : @"";
      after(at, ^{ press(ch, code, mods); });
      at += 50;
    } else if (([verb isEqualToString:@"scroll"] || [verb isEqualToString:@"swipe"]) &&
               parts.count >= 5) {
      double x = parts[1].doubleValue, y = parts[2].doubleValue, dy = parts[3].doubleValue;
      int steps = parts[4].intValue;
      NSArray<NSArray<NSNumber *> *> *events =
          [verb isEqualToString:@"swipe"] ? swipe_events(dy, steps) : nil;
      int count = events ? (int)events.count : steps;
      __block NSScrollView *target = nil;
      __block double from = 0;
      after(at, ^{
        target = scroll_view_at(drive_window(), x, y);
        from = target.contentView.bounds.origin.y;
      });
      for (int i = 0; i < count; i++) {
        NSArray<NSNumber *> *ev = events ? events[i] : nil;
        after(at + frame * (i + 1), ^{
          if (!target) return;
          if (ev) scroll_event(target, ev[0].doubleValue, ev[1].longLongValue, ev[2].longLongValue);
          else scroll_event(target, dy, 0, 0);
        });
      }
      after(at + frame * (count + 1), ^{
        if (frame_log && target) {
          fprintf(frame_log, "# scrolled %.0f %.0f %.0f %.0f\n", wall_ms(), from,
                  target.contentView.bounds.origin.y, NSHeight(target.documentView.frame));
          fflush(frame_log);
        }
      });
      at += frame * (count + 1);
    } else if ([verb isEqualToString:@"resize"] && parts.count >= 4) {
      double dw = parts[1].doubleValue, dh = parts[2].doubleValue;
      int steps = parts[3].intValue;
      for (int i = 0; i < steps; i++) {
        after(at + frame * i, ^{
          NSWindow *w = drive_window();
          NSRect r = w.frame;
          r.size.width += dw / steps;
          r.size.height += dh / steps;
          r.origin.y -= dh / steps;
          [w setFrame:r display:YES];
        });
      }
      at += frame * steps;
    } else if (([verb isEqualToString:@"views"] || [verb isEqualToString:@"offset"]) &&
               parts.count >= 3) {
      double x = parts[1].doubleValue, y = parts[2].doubleValue;
      BOOL is_views = [verb isEqualToString:@"views"];
      after(at, ^{
        NSScrollView *sv = scroll_view_at(drive_window(), x, y);
        if (is_views) {
          report_views(sv);
        } else if (frame_log && sv) {
          fprintf(frame_log, "# offset %.0f %.1f %.1f %.1f\n", wall_ms(),
                  sv.contentView.bounds.origin.y, NSHeight(sv.documentView.frame),
                  NSHeight(sv.contentView.bounds));
          fflush(frame_log);
        }
      });
      at += 50;
    } else if (verb.length > 0) {
      NSLog(@"driver: unknown step %@", line);
    }
  }
}

static void start_busy_log(void) {
  if (!(busy_log = open_log("OMNIGENT_BUSY_LOG"))) return;
  CFRunLoopObserverRef woke = CFRunLoopObserverCreateWithHandler(
      NULL, kCFRunLoopAfterWaiting, true, LONG_MIN,
      ^(CFRunLoopObserverRef u, CFRunLoopActivity a) {
        (void)u, (void)a;
        busy_since = CACurrentMediaTime() * 1000.0;
      });
  CFRunLoopObserverRef sleeps = CFRunLoopObserverCreateWithHandler(
      NULL, kCFRunLoopBeforeWaiting, true, LONG_MAX,
      ^(CFRunLoopObserverRef u, CFRunLoopActivity a) {
        (void)u, (void)a;
        if (busy_since <= 0) return;
        double busy = CACurrentMediaTime() * 1000.0 - busy_since;
        if (busy >= 1.0) fprintf(busy_log, "%.1f %.2f\n", wall_ms() - busy, busy);
        busy_since = 0;
      });
  CFRunLoopAddObserver(CFRunLoopGetMain(), woke, kCFRunLoopCommonModes);
  CFRunLoopAddObserver(CFRunLoopGetMain(), sleeps, kCFRunLoopCommonModes);
  dispatch_source_t flush = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
  dispatch_source_set_timer(flush, DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC, 50 * NSEC_PER_MSEC);
  dispatch_source_set_event_handler(flush, ^{ fflush(busy_log); });
  dispatch_resume(flush);
  CFBridgingRetain(flush);
}

static void start_frames(void) {
  if (!(frame_log = open_log("OMNIGENT_FRAME_LOG"))) return;
  static OmnigentFrameLogger *logger;
  logger = [OmnigentFrameLogger new];
  CADisplayLink *link = [NSScreen.mainScreen displayLinkWithTarget:logger selector:@selector(tick:)];
  [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

__attribute__((constructor)) static void start_driver(void) {
  [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidFinishLaunchingNotification
                                                  object:nil
                                                   queue:NSOperationQueue.mainQueue
                                              usingBlock:^(NSNotification *n) {
                                                (void)n;
                                                start_frames();
                                                start_busy_log();
                                              }];
  signal(SIGUSR2, SIG_IGN);
  dispatch_source_t source =
      dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGUSR2, 0, dispatch_get_main_queue());
  dispatch_source_set_event_handler(source, ^{
    const char *path = getenv("OMNIGENT_DRIVE_FILE");
    NSString *text =
        path ? [NSString stringWithContentsOfFile:@(path) encoding:NSUTF8StringEncoding error:nil]
             : nil;
    if (!text) return NSLog(@"driver: no OMNIGENT_DRIVE_FILE to run");
    [NSApp activateIgnoringOtherApps:YES];
    [drive_window() makeKeyAndOrderFront:nil];
    run_steps([text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]);
  });
  dispatch_resume(source);
  CFBridgingRetain(source);
}
