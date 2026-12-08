import Testing

@testable import QuickReply

/// Verifies the executable module is importable from tests and internal
/// types are visible through @testable.
@Test func executableModuleIsTestable() {
    let filter = PeekFilter.all
    #expect(filter == .all)
}
