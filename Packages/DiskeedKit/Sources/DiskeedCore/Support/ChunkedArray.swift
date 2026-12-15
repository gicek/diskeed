/// A growing list in blocks of fixed size.
///
/// One large array is copied as a whole when it grows, and malloc keeps its memory for later use after it is freed.
/// Small blocks avoid both.
struct ChunkedArray<Element> {
    private static var size: Int { 256 }
    private var chunks: [[Element]] = []
    private(set) var count = 0

    var isEmpty: Bool { count == 0 }
    var first: Element? { chunks.first?.first }

    mutating func append(_ element: Element) {
        if count % Self.size == 0 {
            var chunk: [Element] = []
            chunk.reserveCapacity(Self.size)
            chunks.append(chunk)
        }
        chunks[chunks.count - 1].append(element)
        count += 1
    }

    subscript(_ i: Int) -> Element {
        get { chunks[i / Self.size][i % Self.size] }
        _modify { yield &chunks[i / Self.size][i % Self.size] }
    }
}
