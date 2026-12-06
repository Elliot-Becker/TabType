enum WritingSample {
    /// Keep the edited portion of a draft and discard its unchanged surroundings.
    static func addedText(from original: String, to updated: String) -> String {
        let sharedStart = zip(original, updated).prefix(while: { $0.0 == $0.1 }).count
        let oldTail = original.dropFirst(sharedStart)
        let newTail = updated.dropFirst(sharedStart)
        let sharedEnd = zip(oldTail.reversed(), newTail.reversed()).prefix(while: { $0.0 == $0.1 }).count
        return String(newTail.dropLast(sharedEnd).suffix(12_000))
    }
}
