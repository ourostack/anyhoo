/// The page of a fixed-layout pair that a jump landed on. Readium names a pair by its first page only, so a jump to the
/// second was kept as the page before it (gatefold#75).
struct PairLanding: Equatable {
    /// The page jumped to; behind it, until its own page is in view, the one jumped from, whose late report keeps its name.
    private var files: [String]
    private var arrived = false

    init(opened: String? = nil) { files = opened.map { [$0] } ?? [] }

    mutating func jumped(to file: String) {
        files = [file] + files.filter { $0 != file }.prefix(1)
        arrived = false
    }

    /// The pages in view as Readium reports a place. `standing`: no turn or reflow is moving them, so a page landed on and
    /// now out of view has been left.
    mutating func shown(_ inView: [String], standing: Bool) {
        guard let file = files.first, !inView.isEmpty else { return }
        if inView.contains(file) {
            files = [file]
            arrived = true
        } else if arrived, standing {
            files = []
        }
    }

    /// A pair he turns to is kept by its first page, one he jumped to before included.
    mutating func turned() { files = [] }

    func page(of inView: [String]) -> String? { files.first(where: inView.contains) }
}
