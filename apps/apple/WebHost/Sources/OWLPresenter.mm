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
constexpr CGBitmapInfo kBgraBitmapInfo = static_cast<CGBitmapInfo>(kCGBitmapByteOrder32Little) | static_cast<CGBitmapInfo>(kCGImageAlphaPremultipliedFirst);

struct Slot { IOSurfaceRef surface = nullptr; id<MTLTexture> texture = nil; uint32_t surface_id = 0; bool awaiting_ack = false; };
struct Chain { std::vector<Slot> slots; uint32_t current_id = 0; uint64_t sequence = 0, dropped = 0; size_t busy_peak = 0; };

template <typename Fn> void WithoutActions(bool flush, Fn&& fn) {
  [CATransaction begin]; [CATransaction setDisableActions:YES]; fn(); [CATransaction commit]; if (flush) [CATransaction flush];
}
id<MTLDevice> SharedDevice() { static id<MTLDevice> d = MTLCreateSystemDefaultDevice(); return d; }
id<MTLCommandQueue> SharedQueue() { static id<MTLCommandQueue> q = [SharedDevice() newCommandQueue]; return q; }

id<MTLTexture> TextureForSurface(IOSurfaceRef s) {
  auto d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:IOSurfaceGetWidth(s) height:IOSurfaceGetHeight(s) mipmapped:NO];
  d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
  return [SharedDevice() newTextureWithDescriptor:d iosurface:s plane:0];
}
IOSurfaceRef CreateSurface(int w, int h) {
  const size_t bpr = IOSurfaceAlignProperty(kIOSurfaceBytesPerRow, (size_t)w * 4);
  return IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth: @(w), (id)kIOSurfaceHeight: @(h), (id)kIOSurfaceBytesPerElement: @4, (id)kIOSurfaceBytesPerRow: @(bpr), (id)kIOSurfacePixelFormat: @(kBGRA)});
}
void ReleaseSlot(Slot& s) { s.texture = nil; if (s.surface) { CFRelease(s.surface); s.surface = nullptr; } }
bool SizeMatches(const Slot& s, int w, int h) { return (int)IOSurfaceGetWidth(s.surface) == w && (int)IOSurfaceGetHeight(s.surface) == h; }
bool IsIdle(const Chain& c, const Slot& s) { return !s.awaiting_ack && s.surface_id != c.current_id && !IOSurfaceIsInUse(s.surface); }

Slot* AcquireSlot(Chain& chain, int w, int h) {
  for (auto it = chain.slots.begin(); it != chain.slots.end();) {
    if (IsIdle(chain, *it) && !SizeMatches(*it, w, h)) { ReleaseSlot(*it); it = chain.slots.erase(it); } else ++it;
  }
  Slot* free_slot = nullptr; size_t busy = 0;
  for (Slot& s : chain.slots) { if (SizeMatches(s, w, h) && IsIdle(chain, s)) { if (!free_slot) free_slot = &s; } else ++busy; }
  chain.busy_peak = std::max(chain.busy_peak, busy);
  if (free_slot) return free_slot;
  if (chain.slots.size() >= kMaxSlots) return nullptr;
  IOSurfaceRef surface = CreateSurface(w, h);
  if (!surface) return nullptr;
  chain.slots.push_back(Slot{surface, nil, IOSurfaceGetID(surface), false});
  return &chain.slots.back();
}
const Slot* CurrentSlot(const Chain& c) {
  if (c.current_id == 0) return nullptr;
  for (const Slot& s : c.slots) if (s.surface_id == c.current_id) return &s;
  return nullptr;
}
CGImageRef CreateImage(IOSurfaceRef s) {
  if (IOSurfaceLock(s, kIOSurfaceLockReadOnly, nullptr) != kIOReturnSuccess) return nullptr;
  const size_t w = IOSurfaceGetWidth(s), h = IOSurfaceGetHeight(s), bpr = IOSurfaceGetBytesPerRow(s);
  CFDataRef data = CFDataCreate(kCFAllocatorDefault, static_cast<const UInt8*>(IOSurfaceGetBaseAddress(s)), (CFIndex)(bpr * h));
  IOSurfaceUnlock(s, kIOSurfaceLockReadOnly, nullptr);
  if (!data) return nullptr;
  CGDataProviderRef prov = CGDataProviderCreateWithCFData(data); CFRelease(data);
  CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGImageRef img = CGImageCreate(w, h, 8, 32, bpr, cs, kBgraBitmapInfo, prov, nullptr, false, kCGRenderingIntentDefault);
  CGColorSpaceRelease(cs); CGDataProviderRelease(prov);
  return img;
}
using CGSMainConnectionIDFunction = uint32_t (*)();
}  // namespace

struct Presenter::Impl {
  uint64_t view_id = 0; OWLRenderMode mode = OWLRenderModeRemoteLayer;
  double width = 1, height = 1, scale = 1;
  Chain page, popup; bool popup_visible = false; CGRect popup_rect = CGRectZero;
  id context = nil; CALayer *root = nil, *page_layer = nil, *popup_layer = nil;

  Chain& ChainFor(OWLLayer l) { return l == OWLLayerPopup ? popup : page; }
  void UpdateRootGeometry() { if (root) WithoutActions(false, [&] { root.bounds = CGRectMake(0, 0, width, height); }); }
  Slot* AcquireOrDrop(OWLLayer l, int w, int h) { Chain& c = ChainFor(l); if (Slot* s = AcquireSlot(c, w, h)) return s; ++c.dropped; return nullptr; }

  void Deliver(OWLLayer layer, Slot& slot, int px_w, int px_h, uint64_t paint_nanos, uint64_t blit_nanos) {
    Chain& chain = ChainFor(layer); ++chain.sequence;
    if (mode == OWLRenderModeRemoteLayer) {
      CALayer* target = layer == OWLLayerPopup ? popup_layer : page_layer;
      WithoutActions(true, [&] {
        target.contents = (__bridge id)slot.surface;
        target.frame = CGRectMake(layer == OWLLayerPopup ? popup_rect.origin.x : 0, layer == OWLLayerPopup ? popup_rect.origin.y : 0, px_w / scale, px_h / scale);
        if (layer == OWLLayerPopup) target.hidden = !popup_visible;
      });
      chain.current_id = slot.surface_id;
      Host::Get().Send(OWLMessageKindPresented, 0, view_id, Encoder().U64(OWLFieldLayer, layer).U64(OWLFieldSequence, chain.sequence)
                       .U64(OWLFieldHostTimestampNanos, paint_nanos).U64(OWLFieldHostBlitNanos, blit_nanos).U64(OWLFieldPresentedNanos, NowNanos()).U64(OWLFieldDroppedFrames, chain.dropped));
      return;
    }
    mach_port_t port = IOSurfaceCreateMachPort(slot.surface);
    if (port == MACH_PORT_NULL) return Host::Get().ReportError(view_id, OWLHostErrorRenderFailed, "IOSurfaceCreateMachPort returned no port.");
    slot.awaiting_ack = true; chain.current_id = slot.surface_id;
    Encoder f;
    f.U64(OWLFieldLayer, layer).U64(OWLFieldSequence, chain.sequence).U64(OWLFieldSurfaceIndex, slot.surface_id)
        .U64(OWLFieldPixelWidth, (uint64_t)px_w).U64(OWLFieldPixelHeight, (uint64_t)px_h).Double(OWLFieldScale, scale)
        .U64(OWLFieldHostTimestampNanos, paint_nanos).U64(OWLFieldHostBlitNanos, blit_nanos).U64(OWLFieldDroppedFrames, chain.dropped);
    if (layer == OWLLayerPopup) f.Double(OWLFieldX, popup_rect.origin.x).Double(OWLFieldY, popup_rect.origin.y).Bool(OWLFieldVisible, popup_visible);
    Host::Get().Send(OWLMessageKindFrame, 0, view_id, f, port, MACH_MSG_TYPE_COPY_SEND);
    mach_port_deallocate(mach_task_self(), port);
  }
};

Presenter::Presenter(uint64_t view_id, OWLRenderMode mode) : impl_(std::make_unique<Impl>()) { impl_->view_id = view_id; impl_->mode = mode; }
Presenter::~Presenter() { for (Chain* c : {&impl_->page, &impl_->popup}) for (Slot& s : c->slots) ReleaseSlot(s); }

bool Presenter::Start(std::string* error) {
  if (!SharedDevice() || !SharedQueue()) { *error = "No Metal device is available for copying frames."; return false; }
  if (impl_->mode != OWLRenderModeRemoteLayer) return true;
  Class cls = NSClassFromString(@"CAContext"); SEL factory = NSSelectorFromString(@"contextWithCGSConnection:options:");
  auto main_conn = reinterpret_cast<CGSMainConnectionIDFunction>(dlsym(RTLD_DEFAULT, "CGSMainConnectionID"));
  if (!cls || ![cls respondsToSelector:factory] || !main_conn) { *error = "The private CAContext API is unavailable on this macOS version."; return false; }
  using FactoryFn = id (*)(Class, SEL, uint32_t, NSDictionary*);
  id ctx = reinterpret_cast<FactoryFn>(objc_msgSend)(cls, factory, main_conn(), @{});
  NSNumber* cid = [ctx respondsToSelector:NSSelectorFromString(@"contextId")] ? [ctx valueForKey:@"contextId"] : nil;
  if (!ctx || cid.unsignedIntValue == 0) { *error = "CAContext creation failed; the window server refused a remote context."; return false; }
  CALayer *root = [CALayer layer], *page_layer = [CALayer layer], *popup_layer = [CALayer layer];
  root.anchorPoint = page_layer.anchorPoint = popup_layer.anchorPoint = CGPointZero;
  root.position = CGPointZero; root.geometryFlipped = YES; root.masksToBounds = YES; root.backgroundColor = CGColorGetConstantColor(kCGColorWhite);
  popup_layer.hidden = YES; [root addSublayer:page_layer]; [root addSublayer:popup_layer]; [ctx setValue:root forKey:@"layer"];
  impl_->context = ctx; impl_->root = root; impl_->page_layer = page_layer; impl_->popup_layer = popup_layer;
  impl_->UpdateRootGeometry(); [CATransaction flush];
  Host::Get().Send(OWLMessageKindLayerContext, 0, impl_->view_id, Encoder().U64(OWLFieldContextID, cid.unsignedIntValue));
  return true;
}

void Presenter::SetGeometry(double w, double h, double s) { impl_->width = w; impl_->height = h; impl_->scale = s; impl_->UpdateRootGeometry(); }

bool Presenter::PresentAccelerated(OWLLayer layer, IOSurfaceRef source, int x, int y, int w, int h, uint64_t paint_nanos) {
  if (IOSurfaceGetPixelFormat(source) != kBGRA) { Host::Get().ReportError(impl_->view_id, OWLHostErrorRenderFailed, "CEF delivered a frame that is not BGRA."); return true; }
  Slot* slot = impl_->AcquireOrDrop(layer, w, h);
  if (!slot) return false;
  if (!slot->texture) slot->texture = TextureForSurface(slot->surface);
  id<MTLTexture> src_tex = TextureForSurface(source);
  if (!src_tex || !slot->texture) { Host::Get().ReportError(impl_->view_id, OWLHostErrorRenderFailed, "Could not wrap a frame IOSurface in a Metal texture."); return true; }
  const uint64_t start = NowNanos();
  id<MTLCommandBuffer> buf = [SharedQueue() commandBuffer]; id<MTLBlitCommandEncoder> blit = [buf blitCommandEncoder];
  [blit copyFromTexture:src_tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake((NSUInteger)x, (NSUInteger)y, 0)
             sourceSize:MTLSizeMake((NSUInteger)w, (NSUInteger)h, 1) toTexture:slot->texture destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
  [blit endEncoding]; [buf commit]; [buf waitUntilCompleted];
  if (buf.status != MTLCommandBufferStatusCompleted) {
    const char* d = buf.error.localizedDescription.UTF8String;
    Host::Get().ReportError(impl_->view_id, OWLHostErrorRenderFailed, std::string("Frame copy failed: ") + (d ? d : "unknown Metal error"));
    return true;
  }
  impl_->Deliver(layer, *slot, w, h, paint_nanos, NowNanos() - start);
  return true;
}

bool Presenter::PresentPixels(OWLLayer layer, const void* bgra, int w, int h, uint64_t paint_nanos) {
  Slot* slot = impl_->AcquireOrDrop(layer, w, h);
  if (!slot) return false;
  const uint64_t start = NowNanos();
  if (IOSurfaceLock(slot->surface, 0, nullptr) != kIOReturnSuccess) { Host::Get().ReportError(impl_->view_id, OWLHostErrorRenderFailed, "IOSurfaceLock failed."); return true; }
  auto* dst = static_cast<uint8_t*>(IOSurfaceGetBaseAddress(slot->surface));
  const size_t dst_stride = IOSurfaceGetBytesPerRow(slot->surface), src_stride = (size_t)w * 4;
  const auto* src = static_cast<const uint8_t*>(bgra);
  for (int row = 0; row < h; ++row) memcpy(dst + (size_t)row * dst_stride, src + (size_t)row * src_stride, src_stride);
  IOSurfaceUnlock(slot->surface, 0, nullptr);
  impl_->Deliver(layer, *slot, w, h, paint_nanos, NowNanos() - start);
  return true;
}

void Presenter::SetPopupVisible(bool visible) {
  impl_->popup_visible = visible; if (!visible) impl_->popup.current_id = 0;
  if (impl_->mode == OWLRenderModeRemoteLayer) WithoutActions(true, [&] { impl_->popup_layer.hidden = !visible; if (!visible) impl_->popup_layer.contents = nil; });
  else Host::Get().Send(OWLMessageKindPopupVisibility, 0, impl_->view_id, Encoder().Bool(OWLFieldVisible, visible));
}

void Presenter::SetPopupRect(double x, double y, double w, double h) { impl_->popup_rect = CGRectMake(x, y, w, h); }
void Presenter::AcknowledgeFrame(uint32_t id) { for (Chain* c : {&impl_->page, &impl_->popup}) for (Slot& s : c->slots) if (s.surface_id == id) s.awaiting_ack = false; }
bool Presenter::HasFrame() const { return CurrentSlot(impl_->page) != nullptr; }
uint64_t Presenter::FramesDelivered() const { return impl_->page.sequence + impl_->popup.sequence; }
size_t Presenter::PageRingBusyPeak() const { return impl_->page.busy_peak; }
size_t Presenter::PageRingSlots() const { return impl_->page.slots.size(); }

Presenter::RingState Presenter::PageRing() const {
  RingState st{impl_->page.slots.size(), 0, 0, impl_->page.dropped};
  for (const Slot& s : impl_->page.slots) { st.in_use += IOSurfaceIsInUse(s.surface) ? 1 : 0; st.awaiting_ack += s.awaiting_ack ? 1 : 0; }
  return st;
}

bool Presenter::Snapshot(std::vector<uint8_t>* png, std::string* error) const {
  const Slot* page = CurrentSlot(impl_->page);
  if (!page) { *error = "The page has not rendered a frame yet."; return false; }
  CGImageRef page_img = CreateImage(page->surface);
  if (!page_img) { *error = "Could not read the page frame."; return false; }
  const size_t w = CGImageGetWidth(page_img), h = CGImageGetHeight(page_img);
  CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef ctx = CGBitmapContextCreate(nullptr, w, h, 8, 0, cs, kBgraBitmapInfo); CGColorSpaceRelease(cs);
  if (!ctx) { CGImageRelease(page_img); *error = "Could not allocate the snapshot bitmap."; return false; }
  CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), page_img); CGImageRelease(page_img);
  if (const Slot* popup = impl_->popup_visible ? CurrentSlot(impl_->popup) : nullptr) {
    if (CGImageRef img = CreateImage(popup->surface)) {
      const double s = impl_->scale, ph = (double)CGImageGetHeight(img);
      CGContextDrawImage(ctx, CGRectMake(impl_->popup_rect.origin.x * s, (double)h - impl_->popup_rect.origin.y * s - ph, (double)CGImageGetWidth(img), ph), img);
      CGImageRelease(img);
    }
  }
  CGImageRef composite = CGBitmapContextCreateImage(ctx); CGContextRelease(ctx);
  if (!composite) { *error = "Could not compose the snapshot."; return false; }
  CFMutableDataRef data = CFDataCreateMutable(kCFAllocatorDefault, 0); bool ok = false;
  if (CGImageDestinationRef dst = CGImageDestinationCreateWithData(data, CFSTR("public.png"), 1, nullptr)) {
    CGImageDestinationAddImage(dst, composite, nullptr); ok = CGImageDestinationFinalize(dst); CFRelease(dst);
  }
  CGImageRelease(composite);
  if (ok) { const UInt8* b = CFDataGetBytePtr(data); png->assign(b, b + CFDataGetLength(data)); } else *error = "PNG encoding failed.";
  CFRelease(data);
  return ok;
}
}  // namespace owl
