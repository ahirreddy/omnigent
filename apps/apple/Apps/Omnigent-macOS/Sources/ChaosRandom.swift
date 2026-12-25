#if DEBUG
  import CoreGraphics

  struct SplitMix {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
      state &+= 0x9E37_79B9_7F4A_7C15
      var mixed = (state ^ (state >> 30)) &* 0xBF58_476D_1CE4_E5B9
      mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
      return mixed ^ (mixed >> 31)
    }

    mutating func int(below bound: Int) -> Int { bound > 0 ? Int(next() % UInt64(bound)) : 0 }
    var unit: CGFloat { mutating get { CGFloat(next() >> 11) / CGFloat(UInt64(1) << 53) } }
  }
#endif
