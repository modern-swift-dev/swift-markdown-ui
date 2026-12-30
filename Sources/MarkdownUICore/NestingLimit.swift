package extension Array {
    /// Replaces the elements that `contents` returns something for with it, at every level.
    ///
    /// This doesn't recurse, so it works for elements of any depth.
    func flattened(_ contents: (Element) -> [Element]?) -> [Element] {
        var result: [Element] = []
        var pending = Array(reversed())
        while let element = pending.popLast() {
            if let contents = contents(element) {
                pending += contents.reversed()
            } else {
                result.append(element)
            }
        }
        return result
    }
}
