import Foundation

/// Rotating microcopy: each line has a few interchangeable wordings, picked once per call (and per launch),
/// so the app doesn't repeat itself. A pick is stable while on screen (no flicker on redraw).
enum Copy {
    private(set) static var seed = Int.random(in: 0..<10_000)
    static func reroll() { seed = Int.random(in: 0..<10_000) }

    static func pick(_ key: String, _ options: [String]) -> String {
        let h = key.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return options[(seed &+ h) % options.count]
    }

    static var listening: String { pick("listening", [
        "Pip's listening. Go have a good call.", "All ears. Go win this one.", "Pip's on the perch. Talk away.",
        "Recording. Pip will remember every word.", "Pip's got it. Carry on."]) }
    static var starting: String { pick("starting", [
        "Getting everything ready.", "Fluffing feathers. One second.", "Warming up the perch.", "Almost ready. Say hello."]) }
    static var saving: String { pick("saving", [
        "Saving your call.", "Tucking your call away.", "Putting the call somewhere safe."]) }
    static var writing: String { pick("writing", [
        "Writing it all down", "Pip's taking notes", "Turning talk into text", "Listening back and jotting it down"]) }
    static var uploading: String { pick("uploading", [
        "Uploading to your bucket", "Sending it to your bucket", "Off to your bucket it goes"]) }
    static var empty: (String, String) { let o = [
        ("Nothing to repeat yet.", "Hit the green button when someone starts talking."),
        ("Quiet in here.", "Press the green button when the call starts."),
        ("No calls yet.", "Pip is ready when you are. Press the green button."),
        ("Pip has nothing to say.", "It repeats what it hears. Start a call to give it something.")]
        return o[(seed &+ 7) % o.count] }
    static var noCalls: String { pick("nocalls", [
        "Your calls will show up here.", "Calls land here once you've had one.", "Your first call goes here."]) }
    static var noMatch: String { pick("nomatch", [
        "Nobody said that. Try another word.", "Pip didn't hear that one. Try another word.", "No match. Try a different word."]) }
    static var linkCopied: String { pick("link", [
        "Copied. This link expires in 7 days.", "Link copied. It stops working in 7 days.", "On your clipboard. Gone in 7 days."]) }
}
