#include "OWLPresenter.hpp"

#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>

#include <dlfcn.h>
#include <objc/message.h>
#include <time.h>

#include <algorithm>

#include "OWLHost.hpp"

namespace owl {

uint64_t NowNanos() { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

namespace {

constexpr size_t kMaxSlots = 4;
constexpr OSType kBGRA = 'BGRA';

struct Slot {
  IOSurfaceRef surface = nullptr;
  id<MTLTexture> texture = nil;
  uint32_t surface_id = 0;
  bool awaiting_ack = false;
};

struct Chain {
  std::vector<Slot> slots;
  uint32_t current_id = 0;
  uint64_t sequence = 0;
  uint64_t dropped = 0;
  size_t busy_peak = 0;
};

template <typename Fn>
void WithoutActions(bool flush, Fn&& fn) {
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  fn();
  [CATransaction commit];
  if (flush) [CATransaction flush];
}

id<MTLDevice> SharedDevice() {
  static id<MTLDevice> device = MTLCreateSystemDefaultDevice();
  return device;
}

id<MTLCommandQueue> SharedQueue() {
  static id<MTLCommandQueue> queue = [SharedDevice() newCommandQueue];
  return queue;
}

id<MTLTexture> TextureForSurface(IOSurfaceRef surface) {
  MTLTextureDescriptor* desc =
      [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                         width:IOSurfaceGetWidth(surface)
                                                        height:IOSurfaceGetHeight(surface)
                                                     mipmapped:NO];
  desc.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
  return [SharedDevice() newTextureWithDescriptor:desc iosurface:surface plane:0];
}

IOSurfaceRef CreateSurface(int width, int height) {
  const size_t bpr = IOSurfaceAlignProperty(kIOSurfaceBytesPerRow, (size_t)width * 4);
  NSDictionary* props = @{
    (id)kIOSurfaceWidth : @(width),
    (id)kIOSurfaceHeight : @(height),
    (id)kIOSurfaceBytesPerElement : @4,
    (id)kIOSurfaceBytesPerRow : @(bpr),
    (id)kIOSurfacePixelFormat : @(kBGRA),
  };
  return IOSurfaceCreate((__bridge CFDictionaryRef)props);
}

void ReleaseSlot(Slot& slot) {
  slot.texture = nil;
  if (slot.surface) {
    CFRelease(slot.surface);
    slot.surface = nullptr;
  }
}

bool SizeMatches(const Slot& slot, int w, int h) {
  return (int)IOSurfaceGetWidth(slot.surface) == w && (int)IOSurfaceGetHeight(slot.surface) == h;
}

bool IsIdle(const Chain& chain, const Slot& slot) {
  return !slot.awaiting_ack && slot.surface_id != chain.current_id &&
         !IOSurfaceIsInUse(slot.surface);
}

Slot* AcquireSlot(Chain& chain, int width, int height) {
  for (auto it = chain.slots.begin(); it != chain.slots.end();) {
    if (IsIdle(chain, *it) && !SizeMatches(*it, width, height)) {
      ReleaseSlot(*it);
      it = chain.slots.erase(it);
    } else {
      ++it;
    }
  }
  Slot* free_slot = nullptr;
  size_t busy = 0;
  for (Slot& slot : chain.slots) {
    if (SizeMatches(slot, width, height) && IsIdle(chain, slot)) {
      if (!free_slot) free_slot = &slot;
    } else {
      ++busy;
    }
  }
  chain.busy_peak = std::max(chain.busy_peak, busy);
  if (free_slot) return free_slot;
  if (chain.slots.size() >= kMaxSlots) return nullptr;
  IOSurfaceRef surface = CreateSurface(width, height);
  if (!surface) return nullptr;
  chain.slots.push_back(Slot{surface, nil, IOSurfaceGetID(surface), false});
  return &chain.slots.back();
}

const Slot* CurrentSlot(const Chain& chain) {
  if (chain.current_id == 0) return nullptr;
  for (const Slot& slot : chain.slots) {
    if (slot.surface_id == chain.current_id) return &slot;
  }
  return nullptr;
}

CGImageRef CreateImage(IOSurfaceRef surface) {
  if (IOSurfaceLock(surface, kIOSurfaceLockReadOnly, nullptr) != kIOReturnSuccess) return nullptr;
  const size_t w = IOSurfaceGetWidth(surface), h = IOSurfaceGetHeight(surface);
  const size_t bpr = IOSurfaceGetBytesPerRow(surface);
  CFDataRef data = CFDataCreate(kCFAllocatorDefault,
                                static_cast<const UInt8*>(IOSurfaceGetBaseAddress(surface)),
                                (CFIndex)(bpr * h));
  IOSurfaceUnlock(surface, kIOSurfaceLockReadOnly, nullptr);
  if (!data) return nullptr;
  CGDataProviderRef provider = CGDataProviderCreateWithCFData(data);
  CFRelease(data);
  CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGImageRef image = CGImageCreate(
      w, h, 8, 32, bpr, cs,
      (CGBitmapInfo)kCGBitmapByteOrder32Little | (CGBitmapInfo)kCGImageAlphaPremultipliedFirst,
      provider, nullptr, false, kCGRenderingIntentDefault);
  CGColorSpaceRelease(cs);
  CGDataProviderRelease(provider);
  return image;
}

using CGSMainConnectionIDFunction = uint32_t (*)();

}  // namespace

struct Presenter::Impl {
  uint64_t view_id = 0;
  OWLRenderMode mode = OWLRenderModeRemoteLayer;
  double width = 1, height = 1, scale = 1;
  Chain page, popup;
  bool popup_visible = false;
  CGRect popup_rect = CGRectZero;
  id context = nil;
  CALayer *root = nil, *page_layer = nil, *popup_layer = nil;

  Chain& ChainFor(OWLLayer layer) { return layer == OWLLayerPopup ? popup : page; }

  void UpdateRootGeometry() {
    if (!root) return;
    WithoutActions(false, [&] { root.bounds = CGRectMake(0, 0, width, height); });
  }

  void Deliver(OWLLayer layer, Slot& slot, int px_w, int px_h, uint64_t paint_nanos,
               uint64_t blit_nanos) {
    Chain& chain = ChainFor(layer);
    ++chain.sequence;
    if (mode == OWLRenderModeRemoteLayer) {
      CALayer* target = layer == OWLLayerPopup ? popup_layer : page_layer;
      WithoutActions(true, [&] {
        target.contents = (__bridge id)slot.surface;
        target.frame = CGRectMake(layer == OWLLayerPopup ? popup_rect.origin.x : 0,
                                  layer == OWLLayerPopup ? popup_rect.origin.y : 0,
                                  px_w / scale, px_h / scale);
        if (layer == OWLLayerPopup) target.hidden = !popup_visible;
      });
      chain.current_id = slot.surface_id;
      Host::Get().Send(OWLMessageKindPresented, 0, view_id,
                       Encoder()
                           .U64(OWLFieldLayer, layer)
                           .U64(OWLFieldSequence, chain.sequence)
                           .U64(OWLFieldHostTimestampNanos, paint_nanos)
                           .U64(OWLFieldHostBlitNanos, blit_nanos)
                           .U64(OWLFieldPresentedNanos, NowNanos())
                           .U64(OWLFieldDroppedFrames, chain.dropped));
      return;
    }
    mach_port_t port = IOSurfaceCreateMachPort(slot.surface);
    if (port == MACH_PORT_NULL) {
      Host::Get().ReportError(view_id, OWLHostErrorRenderFailed,
                              "IOSurfaceCreateMachPort returned no port.");
      return;
    }
    slot.awaiting_ack = true;
    chain.current_id = slot.surface_id;
    Encoder fields;
    fields.U64(OWLFieldLayer, layer)
        .U64(OWLFieldSequence, chain.sequence)
        .U64(OWLFieldSurfaceIndex, slot.surface_id)
        .U64(OWLFieldPixelWidth, (uint64_t)px_w)
        .U64(OWLFieldPixelHeight, (uint64_t)px_h)
        .Double(OWLFieldScale, scale)
        .U64(OWLFieldHostTimestampNanos, paint_nanos)
        .U64(OWLFieldHostBlitNanos, blit_nanos)
        .U64(OWLFieldDroppedFrames, chain.dropped);
    if (layer == OWLLayerPopup) {
      fields.Double(OWLFieldX, popup_rect.origin.x)
          .Double(OWLFieldY, popup_rect.origin.y)
          .Bool(OWLFieldVisible, popup_visible);
    }
    Host::Get().Send(OWLMessageKindFrame, 0, view_id, fields, port, MACH_MSG_TYPE_COPY_SEND);
    mach_port_deallocate(mach_task_self(), port);
  }
};

Presenter::Presenter(uint64_t view_id, OWLRenderMode mode) : impl_(std::make_unique<Impl>()) {
  impl_->view_id = view_id;
  impl_->mode = mode;
}

Presenter::~Presenter() {
  for (Chain* chain : {&impl_->page, &impl_->popup}) {
    for (Slot& slot : chain->slots) ReleaseSlot(slot);
  }
}

bool Presenter::Start(std::string* error) {
  if (!SharedDevice() || !SharedQueue()) {
    *error = "No Metal device is available for copying frames.";
    return false;
  }
  if (impl_->mode != OWLRenderModeRemoteLayer) return true;
  Class context_class = NSClassFromString(@"CAContext");
  SEL factory = NSSelectorFromString(@"contextWithCGSConnection:options:");
  auto main_conn =
      reinterpret_cast<CGSMainConnectionIDFunction>(dlsym(RTLD_DEFAULT, "CGSMainConnectionID"));
  if (!context_class || ![context_class respondsToSelector:factory] || !main_conn) {
    *error = "The private CAContext API is unavailable on this macOS version.";
    return false;
  }
  using FactoryFn = id (*)(Class, SEL, uint32_t, NSDictionary*);
  id context = reinterpret_cast<FactoryFn>(objc_msgSend)(context_class, factory, main_conn(), @{});
  NSNumber* context_id = [context respondsToSelector:NSSelectorFromString(@"contextId")]
                             ? [context valueForKey:@"contextId"]
                             : nil;
  if (!context || context_id.unsignedIntValue == 0) {
    *error = "CAContext creation failed; the window server refused a remote context.";
    return false;
  }
  CALayer *root = [CALayer layer], *page_layer = [CALayer layer], *popup_layer = [CALayer layer];
  root.anchorPoint = page_layer.anchorPoint = popup_layer.anchorPoint = CGPointZero;
  root.position = CGPointZero;
  root.geometryFlipped = YES;
  root.masksToBounds = YES;
  root.backgroundColor = CGColorGetConstantColor(kCGColorWhite);
  popup_layer.hidden = YES;
  [root addSublayer:page_layer];
  [root addSublayer:popup_layer];
  [context setValue:root forKey:@"layer"];
  impl_->context = context;
  impl_->root = root;
  impl_->page_layer = page_layer;
  impl_->popup_layer = popup_layer;
  impl_->UpdateRootGeometry();
  [CATransaction flush];
  Host::Get().Send(OWLMessageKindLayerContext, 0, impl_->view_id,
                   Encoder().U64(OWLFieldContextID, context_id.unsignedIntValue));
  return true;
}

void Presenter::SetGeometry(double width, double height, double scale) {
  impl_->width = width;
  impl_->height = height;
  impl_->scale = scale;
  impl_->UpdateRootGeometry();
}

bool Presenter::PresentAccelerated(OWLLayer layer, IOSurfaceRef source, int x, int y, int width,
                                   int height, uint64_t paint_nanos) {
  if (IOSurfaceGetPixelFormat(source) != kBGRA) {
    Host::Get().ReportError(impl_->view_id, OWLHostErrorRenderFailed,
                            "CEF delivered a frame that is not BGRA.");
    return true;
  }
  Chain& chain = impl_->ChainFor(layer);
  Slot* slot = AcquireSlot(chain, width, height);
  if (!slot) {
    ++chain.dropped;
    return false;
  }
  if (!slot->texture) slot->texture = TextureForSurface(slot->surface);
  id<MTLTexture> src_tex = TextureForSurface(source);
  if (!src_tex || !slot->texture) {
    Host::Get().ReportError(impl_->view_id, OWLHostErrorRenderFailed,
                            "Could not wrap a frame IOSurface in a Metal texture.");
    return true;
  }
  const uint64_t blit_start = NowNanos();
  id<MTLCommandBuffer> buf = [SharedQueue() commandBuffer];
  id<MTLBlitCommandEncoder> blit = [buf blitCommandEncoder];
  [blit copyFromTexture:src_tex
            sourceSlice:0
            sourceLevel:0
           sourceOrigin:MTLOriginMake((NSUInteger)x, (NSUInteger)y, 0)
             sourceSize:MTLSizeMake((NSUInteger)width, (NSUInteger)height, 1)
              toTexture:slot->texture
       destinationSlice:0
       destinationLevel:0
      destinationOrigin:MTLOriginMake(0, 0, 0)];
  [blit endEncoding];
  [buf commit];
  [buf waitUntilCompleted];
  if (buf.status != MTLCommandBufferStatusCompleted) {
    const char* detail = buf.error.localizedDescription.UTF8String;
    Host::Get().ReportError(impl_->view_id, OWLHostErrorRenderFailed,
                            std::string("Frame copy failed: ") +
                                (detail ? detail : "unknown Metal error"));
    return true;
  }
  impl_->Deliver(layer, *slot, width, height, paint_nanos, NowNanos() - blit_start);
  return true;
}

bool Presenter::PresentPixels(OWLLayer layer, const void* bgra, int width, int height,
                              uint64_t paint_nanos) {
  Chain& chain = impl_->ChainFor(layer);
  Slot* slot = AcquireSlot(chain, width, height);
  if (!slot) {
    ++chain.dropped;
    return false;
  }
  const uint64_t copy_start = NowNanos();
  if (IOSurfaceLock(slot->surface, 0, nullptr) != kIOReturnSuccess) {
    Host::Get().ReportError(impl_->view_id, OWLHostErrorRenderFailed, "IOSurfaceLock failed.");
    return true;
  }
  auto* dst = static_cast<uint8_t*>(IOSurfaceGetBaseAddress(slot->surface));
  const size_t dst_stride = IOSurfaceGetBytesPerRow(slot->surface), src_stride = (size_t)width * 4;
  const auto* src = static_cast<const uint8_t*>(bgra);
  for (int row = 0; row < height; ++row) {
    memcpy(dst + (size_t)row * dst_stride, src + (size_t)row * src_stride, src_stride);
  }
  IOSurfaceUnlock(slot->surface, 0, nullptr);
  impl_->Deliver(layer, *slot, width, height, paint_nanos, NowNanos() - copy_start);
  return true;
}

void Presenter::SetPopupVisible(bool visible) {
  impl_->popup_visible = visible;
  if (!visible) impl_->popup.current_id = 0;
  if (impl_->mode == OWLRenderModeRemoteLayer) {
    WithoutActions(true, [&] {
      impl_->popup_layer.hidden = !visible;
      if (!visible) impl_->popup_layer.contents = nil;
    });
  } else {
    Host::Get().Send(OWLMessageKindPopupVisibility, 0, impl_->view_id,
                     Encoder().Bool(OWLFieldVisible, visible));
  }
}

void Presenter::SetPopupRect(double x, double y, double width, double height) {
  impl_->popup_rect = CGRectMake(x, y, width, height);
}

void Presenter::AcknowledgeFrame(uint32_t surface_id) {
  for (Chain* chain : {&impl_->page, &impl_->popup}) {
    for (Slot& slot : chain->slots) {
      if (slot.surface_id == surface_id) slot.awaiting_ack = false;
    }
  }
}

bool Presenter::HasFrame() const { return CurrentSlot(impl_->page) != nullptr; }
uint64_t Presenter::FramesDelivered() const { return impl_->page.sequence + impl_->popup.sequence; }
size_t Presenter::PageRingBusyPeak() const { return impl_->page.busy_peak; }
size_t Presenter::PageRingSlots() const { return impl_->page.slots.size(); }

Presenter::RingState Presenter::PageRing() const {
  RingState state{impl_->page.slots.size(), 0, 0, impl_->page.dropped};
  for (const Slot& slot : impl_->page.slots) {
    state.in_use += IOSurfaceIsInUse(slot.surface) ? 1 : 0;
    state.awaiting_ack += slot.awaiting_ack ? 1 : 0;
  }
  return state;
}

bool Presenter::Snapshot(std::vector<uint8_t>* png, std::string* error) const {
  const Slot* page = CurrentSlot(impl_->page);
  if (!page) {
    *error = "The page has not rendered a frame yet.";
    return false;
  }
  CGImageRef page_image = CreateImage(page->surface);
  if (!page_image) {
    *error = "Could not read the page frame.";
    return false;
  }
  const size_t w = CGImageGetWidth(page_image), h = CGImageGetHeight(page_image);
  CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef ctx = CGBitmapContextCreate(
      nullptr, w, h, 8, 0, cs,
      (CGBitmapInfo)kCGBitmapByteOrder32Little | (CGBitmapInfo)kCGImageAlphaPremultipliedFirst);
  CGColorSpaceRelease(cs);
  if (!ctx) {
    CGImageRelease(page_image);
    *error = "Could not allocate the snapshot bitmap.";
    return false;
  }
  CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), page_image);
  CGImageRelease(page_image);
  if (const Slot* popup = impl_->popup_visible ? CurrentSlot(impl_->popup) : nullptr) {
    if (CGImageRef popup_img = CreateImage(popup->surface)) {
      const double s = impl_->scale, ph = (double)CGImageGetHeight(popup_img);
      CGContextDrawImage(ctx, CGRectMake(impl_->popup_rect.origin.x * s,
                                         (double)h - impl_->popup_rect.origin.y * s - ph,
                                         (double)CGImageGetWidth(popup_img), ph),
                         popup_img);
      CGImageRelease(popup_img);
    }
  }
  CGImageRef composite = CGBitmapContextCreateImage(ctx);
  CGContextRelease(ctx);
  if (!composite) {
    *error = "Could not compose the snapshot.";
    return false;
  }
  CFMutableDataRef data = CFDataCreateMutable(kCFAllocatorDefault, 0);
  bool ok = false;
  if (CGImageDestinationRef dst =
          CGImageDestinationCreateWithData(data, CFSTR("public.png"), 1, nullptr)) {
    CGImageDestinationAddImage(dst, composite, nullptr);
    ok = CGImageDestinationFinalize(dst);
    CFRelease(dst);
  }
  CGImageRelease(composite);
  if (ok) {
    const UInt8* bytes = CFDataGetBytePtr(data);
    png->assign(bytes, bytes + CFDataGetLength(data));
  } else {
    *error = "PNG encoding failed.";
  }
  CFRelease(data);
  return ok;
}

}  // namespace owl
