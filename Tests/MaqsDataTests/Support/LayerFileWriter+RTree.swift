import Foundation

extension LayerFileWriter {
    /// Replaces the nodes of the R*Tree `table` by `levels` of them, in which all 51 entries of a node lead to the node
    /// below, as a crafted file can. So a search reads 51 nodes on the second level, 51 × 51 on the third, and never
    /// ends with 40 levels in 50 kB. It finds nothing: the entries of the last node lie at 170° E, 80° N.
    ///
    /// SQLite refuses to write to an R*Tree's own tables. The nodes go into an ordinary table with a name as long, and
    /// the two change names in the file's bytes.
    static func makeEndless(_ table: String, levels: Int, in url: URL) throws {
        let (real, crafted) = ("\(table)_node", "\(table)_fake")
        var sql = "CREATE TABLE \"\(crafted)\"(nodeno INTEGER PRIMARY KEY, data);"
        for level in 1...levels {
            let isLast = level == levels
            // The depth of the tree, only in the first node, then how many entries follow.
            var node = Data(bigEndian(UInt16(level == 1 ? levels - 1 : 0)) + bigEndian(UInt16(51)))
            for entry in 0..<51 {
                node.append(contentsOf: bigEndian(UInt64(isLast ? 1_000_000 + entry : level + 1)))
                for bound in isLast ? [170, 171, 80, 81] : [-180, 180, -90, 90] as [Float] {
                    node.append(contentsOf: bigEndian(bound.bitPattern))
                }
            }
            sql += "INSERT INTO \"\(crafted)\" VALUES (\(level), x'\(node.map { String(format: "%02x", $0) }.joined())');"
        }
        try execute(sql, in: url)
        var data = try Data(contentsOf: url)
        let (toCrafted, toReal) = (places(of: real, in: data), places(of: crafted, in: data))
        for range in toCrafted { data.replaceSubrange(range, with: Data(crafted.utf8)) }
        for range in toReal { data.replaceSubrange(range, with: Data(real.utf8)) }
        try data.write(to: url)
    }

    private static func places(of name: String, in data: Data) -> [Range<Data.Index>] {
        var found: [Range<Data.Index>] = []
        while let next = data.range(of: Data(name.utf8), in: (found.last?.upperBound ?? data.startIndex)..<data.endIndex) {
            found.append(next)
        }
        return found
    }

    private static func bigEndian(_ value: some FixedWidthInteger) -> [UInt8] {
        withUnsafeBytes(of: value.bigEndian) { Array($0) }
    }
}
