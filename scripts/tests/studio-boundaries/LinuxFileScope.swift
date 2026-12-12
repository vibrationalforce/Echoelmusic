#if os(Linux)
  import Foundation
  // A plain temporary directory has neither Apple security scopes nor Files coordination.
  // Exercise the same project IO, conflicts, spatial editing and undo, single writer only.
  extension URL {
    func startAccessingSecurityScopedResource() -> Bool { false }
    func stopAccessingSecurityScopedResource() { preconditionFailure("Not acquired") }
  }
  struct NSFileCoordinator {
    enum Options { case forMerging }
    init(filePresenter: Any?) {}
    func coordinate(
      writingItemAt item: URL, options: Options, error: inout NSError?, byAccessor: (URL) -> Void
    ) {
      byAccessor(item)
    }
  }
#endif
