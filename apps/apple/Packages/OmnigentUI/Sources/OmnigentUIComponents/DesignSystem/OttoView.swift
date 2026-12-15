public import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The shared vector mascot. The same Core Animation layers handle gaze and activity.
public struct OttoView {
  /// Horizontal and vertical offset for the eyes when idle.
  public var gaze: CGSize
  /// Whether Otto shows activity with a gentle bob.
  public var isWorking: Bool

  /// Creates Otto with an initial gaze and activity state.
  public init(gaze: CGSize = .zero, isWorking: Bool = false) {
    self.gaze = gaze
    self.isWorking = isWorking
  }

  /// Builds the vector artwork and exposes it as one accessible image.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let host = LoopingLayerHost()
    update(host, in: context)
    #if os(macOS)
      host.setAccessibilityElement(true)
      host.setAccessibilityLabel("Otto")
      host.setAccessibilityRole(.image)
    #else
      host.isAccessibilityElement = true
      host.accessibilityLabel = "Otto"
      host.accessibilityTraits = .image
    #endif
    return host
  }

  /// Updates the existing layers while respecting Reduce Motion and window activity.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let host = view as? LoopingLayerHost else { return }
    host.gaze = isWorking || context.accessibilityReduceMotion ? .zero : gaze
    host.configure(
      shape: .otto, motion: .bob(amplitude: 2, duration: 0.8),
      colors: LoopingColors(.secondary, for: .otto, in: context),
      isAnimating: isWorking && !context.accessibilityReduceMotion && context.windowIsActive)
  }
}

/// Parsed Otto paths, built once.
@MainActor
final class OttoPaths {
  static let shared = OttoPaths()

  private let paths: [CGPath]

  private init() {
    paths = OttoArt.parts.map { SVGPath.parse($0.path) }
  }

  func path(_ index: Int) -> CGPath { paths[index] }
}

/// A parser for the absolute `M`, `L`, `C` and `Z` path commands the mascot art uses.
nonisolated enum SVGPath {
  static func parse(_ data: String) -> CGPath {
    let path = CGMutablePath()
    var numbers: [CGFloat] = []
    var command: Character?
    var token = ""

    func endNumber() {
      if let value = Double(token) { numbers.append(CGFloat(value)) }
      token = ""
    }
    for character in data {
      if character.isLetter, character != "e" {
        endNumber()
        if let command { apply(command, numbers, to: path) }
        numbers.removeAll(keepingCapacity: true)
        command = character
      } else if character == " " || character == "," {
        endNumber()
      } else if character == "-", !token.isEmpty, token.last != "e" {
        endNumber()
        token.append(character)
      } else {
        token.append(character)
      }
    }
    endNumber()
    if let command { apply(command, numbers, to: path) }
    return path
  }

  private static func apply(_ command: Character, _ numbers: [CGFloat], to path: CGMutablePath) {
    func point(_ index: Int) -> CGPoint { CGPoint(x: numbers[index], y: numbers[index + 1]) }
    switch command {
    case "M", "L":
      for index in stride(from: 0, to: numbers.count - 1, by: 2) {
        if command == "M", index == 0 {
          path.move(to: point(index))
        } else {
          path.addLine(to: point(index))
        }
      }
    case "C":
      for index in stride(from: 0, to: numbers.count - 5, by: 6) {
        path.addCurve(to: point(index + 4), control1: point(index), control2: point(index + 2))
      }
    case "Z":
      path.closeSubpath()
    default:
      break
    }
  }
}
