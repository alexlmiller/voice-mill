import Foundation
// Android's C library supplies the `Float` math functions Foundation brings in elsewhere.
#if canImport(Android)
import Android
#endif

/// Lexicon-constrained CTC beam search over a swipe lexicon's key-path trie, as
/// `Tools/KeyVoxSwipeModel/beam_search.c` runs it.
///
/// Each beam entry is a trie node (a key-path prefix) with the log-probability of every
/// alignment so far that spells exactly that prefix, split by whether the last frame was a blank
/// or the prefix's last key. After each frame the beam keeps the prefixes with the highest
/// pruning score, `log p / max(depth, 1)^gamma + beta * depth`, which keeps short prefixes from
/// crowding out longer ones. After the last frame, every surviving prefix that ends a word is a
/// candidate, with the exact CTC log-probability of its full key path.
enum SwipeBeamSearch {
    /// A trie node that ends at least one form, and the log-probability of its key path.
    struct Ending {
        let node: Int
        let logProbability: Float
    }

    private struct Entry {
        var node: Int32
        var blank: Float
        var key: Float
        var score: Float
    }

    /// - Parameters:
    ///   - emissions: Frame-major log-probabilities, `symbols` per frame, the blank first and then
    ///     each key in the lexicon's key order.
    ///   - keyOfLetter: For each of the lexicon's keys, the key on screen it lies on
    ///     (`SwipeKeys`): two lexicon keys in a row on one key on screen are a repeat, which takes
    ///     a blank between them, as a letter repeated on its own key does.
    static func endings(
        emissions: [Float],
        symbols: Int,
        lexicon: SwipeLexicon.Tables,
        keyOfLetter: [Int],
        pruning: SwipeModelSettings.Pruning
    ) -> [Ending] {
        let frames = emissions.count / symbols
        // Open-addressed table sized to the active frontier instead of allocating
        // 4 bytes per lexicon node (~1.08 MB for the 270k-node English trie) per swipe.
        var tableSize = 256
        let minSize = max(256, pruning.beam * 16)
        while tableSize < minSize { tableSize &<<= 1 }
        var mask = tableSize - 1
        var tableKeys = [Int32](repeating: -1, count: tableSize)
        var tableVals = [Int32](repeating: -1, count: tableSize)
        var touched = [Int]()
        touched.reserveCapacity(minSize / 2)

        var current = [Entry(node: 0, blank: 0, key: -.infinity, score: 0)]
        var next: [Entry] = []
        next.reserveCapacity(minSize / 2)
        let gamma = Float(pruning.gamma)
        let beta = Float(pruning.beta)
        let lengthPow: [Float] = (0..<64).map { d in pow(d > 1 ? Float(d) : 1, gamma) }

        @inline(__always) func hashSlot(_ node: Int32, _ m: Int) -> Int {
            Int((UInt32(bitPattern: node) &* 2_654_435_761) &>> 16) & m
        }

        func rehash() {
            tableSize &<<= 1
            mask = tableSize - 1
            tableKeys = [Int32](repeating: -1, count: tableSize)
            tableVals = [Int32](repeating: -1, count: tableSize)
            touched.removeAll(keepingCapacity: true)
            for idx in next.indices {
                let k = next[idx].node
                var pos = hashSlot(k, mask)
                while tableKeys[pos] != -1 { pos = (pos + 1) & mask }
                tableKeys[pos] = k
                tableVals[pos] = Int32(idx)
                touched.append(pos)
            }
        }

        for frame in 0..<frames {
            let emission = frame * symbols
            next.removeAll(keepingCapacity: true)
            func accumulate(_ node: Int, blank: Float, key: Float) {
                let k = Int32(node)
                if (next.count + 1) * 2 >= tableSize { rehash() }
                var pos = hashSlot(k, mask)
                while true {
                    let existing = tableKeys[pos]
                    if existing == k {
                        let index = Int(tableVals[pos])
                        next[index].blank = addLog(next[index].blank, blank)
                        next[index].key = addLog(next[index].key, key)
                        return
                    }
                    if existing == -1 {
                        tableKeys[pos] = k
                        tableVals[pos] = Int32(next.count)
                        touched.append(pos)
                        next.append(Entry(node: k, blank: blank, key: key, score: 0))
                        return
                    }
                    pos = (pos + 1) & mask
                }
            }
            for entry in current {
                let node = Int(entry.node)
                let total = addLog(entry.blank, entry.key)
                let stayKey = node > 0 ? entry.key + emissions[emission + Int(lexicon.nodeKey[node]) + 1] : -.infinity
                accumulate(node, blank: total + emissions[emission], key: stayKey)
                for childIndex in Int(lexicon.childStart[node])..<Int(lexicon.childStart[node + 1]) {
                    let child = Int(lexicon.childNode[childIndex])
                    let key = Int(lexicon.nodeKey[child])
                    let before = node > 0 && keyOfLetter[Int(lexicon.nodeKey[node])] == keyOfLetter[key] ? entry.blank : total
                    accumulate(child, blank: -.infinity, key: before + emissions[emission + key + 1])
                }
            }
            for pos in touched {
                tableKeys[pos] = -1
            }
            touched.removeAll(keepingCapacity: true)
            for index in next.indices {
                let node = Int(next[index].node)
                let depth = Int(lexicon.nodeDepth[node])
                let denom = depth < lengthPow.count ? lengthPow[depth] : pow(depth > 1 ? Float(depth) : 1, gamma)
                next[index].score = addLog(next[index].blank, next[index].key) / denom + beta * Float(depth)
            }
            if next.count > pruning.beam {
                next.sort { $0.score > $1.score }
                next.removeLast(next.count - pruning.beam)
            }
            swap(&current, &next)
        }
        return current.compactMap { entry in
            let node = Int(entry.node)
            guard lexicon.formStart[node + 1] > lexicon.formStart[node] else { return nil }
            return Ending(node: node, logProbability: addLog(entry.blank, entry.key))
        }
    }

    private static func addLog(_ a: Float, _ b: Float) -> Float {
        if a == -.infinity { return b }
        if b == -.infinity { return a }
        let high = max(a, b)
        return high + log1p(exp(-abs(a - b)))
    }
}
