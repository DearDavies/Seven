struct ImageTranslationSelection {
    struct Position: Comparable {
        let block: Int
        let offset: Int

        static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.block, lhs.offset) < (rhs.block, rhs.offset)
        }
    }

    let anchor: Position
    var focus: Position
}
