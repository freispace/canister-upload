import Foundation

func require<Value>(_ value: Value?) throws -> Value {
    guard let value else { throw Problem("Expected a value in the test.") }
    return value
}

func expectProblem(_ operation: () throws -> Inventory) {
    do {
        _ = try operation()
        preconditionFailure("Expected the parser to reject the export.")
    } catch {
        precondition(error is Problem)
    }
}

@main
struct Runner {
    static func main() async throws {
        let inventory = InventoryTests()
        try inventory.testExampleExport()
        try inventory.testNestedTreeAndHash()
        inventory.testRejectsIncompleteInventory()
        try await FreispaceTests().testConnectionPaginationCreationAndTransfer()
        print("Passed four parser and API tests.")
    }
}
