// Delivers view pixels via host-owned IOSurfaces (CAContext remote layer or Mach port frames).
#pragma once

#include <IOSurface/IOSurfaceRef.h>

#include <cstdint>
#include <memory>
#include <string>
#include <vector>

#include "owl_protocol.h"

namespace owl {

class Presenter {
 public:
  struct RingState {
    size_t slots = 0;
    size_t in_use = 0;
    size_t awaiting_ack = 0;
    uint64_t dropped = 0;
  };

  Presenter(uint64_t view_id, OWLRenderMode mode);
  ~Presenter();
  Presenter(const Presenter&) = delete;
  Presenter& operator=(const Presenter&) = delete;

  bool Start(std::string* error);
  void SetGeometry(double width, double height, double scale);
  bool PresentAccelerated(OWLLayer layer, IOSurfaceRef source, int x, int y, int width, int height,
                          uint64_t paint_nanos);
  bool PresentPixels(OWLLayer layer, const void* bgra, int width, int height,
                     uint64_t paint_nanos);
  void SetPopupVisible(bool visible);
  void SetPopupRect(double x, double y, double width, double height);
  void AcknowledgeFrame(uint32_t surface_id);
  bool HasFrame() const;
  uint64_t FramesDelivered() const;
  RingState PageRing() const;
  size_t PageRingBusyPeak() const;
  size_t PageRingSlots() const;
  bool Snapshot(std::vector<uint8_t>* png, std::string* error) const;

 private:
  struct Impl;
  std::unique_ptr<Impl> impl_;
};

uint64_t NowNanos();

}  // namespace owl
