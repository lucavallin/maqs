import Foundation
import Testing

@testable import MaqsUI

@MainActor @Suite(.timeLimit(.minutes(1))) struct SnapshotQueueTests {
    private let queue = SnapshotQueue()

    @Test func tenAtOnceRunOneByOne() async {
        var inside = 0, most = 0
        var order: [Int] = []
        let tasks = (0..<10).map { number in
            Task {
                #expect(await queue.enter())
                inside += 1
                most = max(most, inside)
                order.append(number)
                for _ in 0..<5 { await Task.yield() }
                inside -= 1
                queue.leave()
            }
        }
        for task in tasks { await task.value }
        #expect(most == 1)
        #expect(order.count == 10)
    }

    @Test func turnsGoInTheOrderTheyWereAskedFor() async {
        #expect(await queue.enter())
        var order: [Int] = []
        var tasks: [Task<Void, Never>] = []
        for number in 0..<4 {
            tasks.append(Task {
                if await queue.enter() { order.append(number) }
                queue.leave()
            })
            while queue.waitingCount <= number { await Task.yield() }
        }
        queue.leave()
        for task in tasks { await task.value }
        #expect(order == [0, 1, 2, 3])
    }

    /// One that gives up while it waits holds up nobody.
    @Test func aCancelledWaitLeavesTheQueue() async {
        #expect(await queue.enter())
        let gone = Task { await queue.enter() }
        while queue.waitingCount == 0 { await Task.yield() }
        let next = Task { await queue.enter() }
        while queue.waitingCount < 2 { await Task.yield() }
        gone.cancel()
        #expect(await gone.value == false)
        queue.leave()
        #expect(await next.value)
        queue.leave()
        #expect(await queue.enter())
    }
}

extension SharedGatewaySuite {
    /// Beside the pictures' own tests, which use the same folder.
    @Suite struct SnapshotStyleFileTests {
        @Test func theFileHoldsTheStyleUntilItIsRemoved() throws {
            let file = try SnapshotStyleFile.write(Data("{}".utf8))
            #expect(try Data(contentsOf: file) == Data("{}".utf8))
            SnapshotStyleFile.remove()
            #expect(!FileManager.default.fileExists(atPath: file.path))
            #expect(!FileManager.default.fileExists(atPath: SnapshotStyleFile.directory.path))
        }

        /// What a killed process left behind goes with the next picture.
        @Test func aNewFileReplacesWhatWasLeftBehind() throws {
            let left = try SnapshotStyleFile.write(Data("{}".utf8)).deletingLastPathComponent().appending(path: "left")
            try Data().write(to: left)
            let file = try SnapshotStyleFile.write(Data("{}".utf8))
            defer { SnapshotStyleFile.remove() }
            #expect(!FileManager.default.fileExists(atPath: left.path))
            #expect(FileManager.default.fileExists(atPath: file.path))
        }
    }
}
