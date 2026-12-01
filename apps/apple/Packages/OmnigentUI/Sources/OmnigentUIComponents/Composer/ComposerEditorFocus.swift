import SwiftUI

/// The native editor owns its responder. SwiftUI editors register with the focus system.
@propertyWrapper
struct ComposerEditorFocus: DynamicProperty {
  @FocusState private var frameworkFocus: Bool
  #if os(macOS)
    @Environment(\.usesAppKitComposer) private var usesAppKitComposer
    @State private var responderFocus = false
  #endif

  var wrappedValue: Bool {
    get { binding.wrappedValue }
    nonmutating set { binding.wrappedValue = newValue }
  }

  struct Bindings {
    let binding: Binding<Bool>
    let framework: FocusState<Bool>.Binding
  }

  var projectedValue: Bindings { Bindings(binding: binding, framework: $frameworkFocus) }

  private var binding: Binding<Bool> {
    #if os(macOS)
      if usesAppKitComposer { return $responderFocus }
    #endif
    return Binding(get: { frameworkFocus }, set: { frameworkFocus = $0 })
  }
}
