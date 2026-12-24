import Loom

// Conformances stated in another file than the model's (`01` §11 `ConformanceTests`, `02` §6.10).

/// The compiler takes `Equatable` off the list it hands the macro once the type states it
/// anywhere, so `CaseBlindElsewhere` has no generated `Equatable` extension.
extension CaseBlindElsewhere: Equatable {
  static func == (lhs: CaseBlindElsewhere, rhs: CaseBlindElsewhere) -> Bool {
    lhs.name.lowercased() == rhs.name.lowercased()
  }
}

extension IdentifiableOtherFile: Identifiable {}
