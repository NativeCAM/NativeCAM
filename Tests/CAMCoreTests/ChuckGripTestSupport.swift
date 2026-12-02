@testable import CAMCore

extension Project {
    /// The project with its rotary blank's Held in chuck entered as 0 (#284): the length starts at the jaw face, as every
    /// rotary job before #284 was read, so it posts byte for byte as before. The rotary demos leave it unset (it's how
    /// the user holds the blank) and are refused until it's entered, so tests of what they cut enter it.
    func heldAtJawFace() -> Project {
        var p = self
        if p.stock.rotary?.chuckGrip == nil { p.stock.rotary?.chuckGrip = 0 }
        return p
    }
}
