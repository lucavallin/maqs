import MaqsCore
import Testing
@testable import MaqsDemo

/// The strings the demo keeps under `requestedPacks` for the packs whose install has not ended (ADR 0033):
/// `region:<id>` and `base:<id>`, read back into the packs to install again after a relaunch.
@Suite struct RequestedPacksTests {
    @Test("a region is stored as region:<id> and a base pack as base:<id>")
    func packsAreStoredAsKindAndID() {
        let entries = RequestedPacks.entries(for: [.region("friuli-venezia-giulia"), .base("triveneto")])
        #expect(entries == ["region:friuli-venezia-giulia", "base:triveneto"])
    }

    @Test("a region and a base pack read back as they were stored, in order")
    func packsRoundTrip() {
        let packs: [PackID] = [.base("triveneto"), .region("friuli-venezia-giulia")]
        #expect(RequestedPacks.packs(from: RequestedPacks.entries(for: packs)) == packs)
    }

    @Test("an id of 64 characters, the longest the id rule allows, reads back")
    func theLongestValidIDIsKept() {
        let id = String(repeating: "a", count: 64)
        #expect(RequestedPacks.packs(from: ["region:\(id)"]) == [.region(id)])
    }

    @Test("an entry that does not parse is dropped and the entries around it are kept",
          arguments: [
            "",                                             // empty
            "veneto",                                       // no prefix
            "pack:veneto",                                  // an unknown prefix
            "Region:veneto",                                // prefixes are lowercase
            "region:",                                      // an empty id
            "base:Triveneto",                               // ids are lowercase kebab-case
            "region:-veneto",
            "region:veneto-",
            "region:friuli--venezia",
            "region:veneto:x",
            "region:../veneto",
            "region: veneto",
            "region:v\u{0301}eneto",                        // a combining mark is not a letter of the rule
            "base:" + String(repeating: "a", count: 65),    // longer than 64 characters
          ])
    func malformedEntriesAreDropped(entry: String) {
        let packs = RequestedPacks.packs(from: ["region:veneto", entry, "base:triveneto"])
        #expect(packs == [.region("veneto"), .base("triveneto")])
    }

    @Test("a pack stored twice reads back once, where it first appears")
    func duplicatesCollapse() {
        let packs = RequestedPacks.packs(from: ["region:veneto", "base:triveneto", "region:veneto", "base:triveneto"])
        #expect(packs == [.region("veneto"), .base("triveneto")])
    }

    @Test("a region and a base pack with the same id are two packs")
    func theKindTellsPacksApart() {
        #expect(RequestedPacks.packs(from: ["region:triveneto", "base:triveneto"]) == [.region("triveneto"), .base("triveneto")])
    }

    // MARK: Installs

    @Test("the only install of a pack is its newest, so it drops the pack from the store when it ends")
    func theOnlyInstallIsTheNewest() {
        var installs = RequestedPacks.Installs()
        let install = installs.start(.region("veneto"))
        #expect(installs.isNewest(install, of: .region("veneto")))
    }

    @Test("an install that ends after a newer one of its pack started, after a cancel and a second tap, is not the newest")
    func aCancelledInstallEndingLateIsNotTheNewest() {
        var installs = RequestedPacks.Installs()
        let cancelled = installs.start(.region("veneto"))
        let again = installs.start(.region("veneto"))
        #expect(!installs.isNewest(cancelled, of: .region("veneto")))
        #expect(installs.isNewest(again, of: .region("veneto")))
    }

    @Test("installs of other packs, a base pack with the same id included, leave a pack's newest install the newest")
    func otherPacksDoNotCount() {
        var installs = RequestedPacks.Installs()
        let install = installs.start(.region("veneto"))
        _ = installs.start(.base("veneto"))
        _ = installs.start(.region("friuli-venezia-giulia"))
        #expect(installs.isNewest(install, of: .region("veneto")))
    }
}
