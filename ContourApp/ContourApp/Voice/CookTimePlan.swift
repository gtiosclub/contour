//
//  CookTimePlan.swift
//  ContourApp — throwaway multi-step demo, not for merging
//
//  "cook for a minute and a half" to Time Cook, 1, 3, 0, Start on the Magic Chef,
//  or to 1, 3, 0, Start on a panel with no Time Cook key where a tap on a number
//  doesn't cook, on the phone with no server. The real versions are #165 (cook
//  times) and #161 (walking the steps).
//

import ContourCore
import Foundation
import SurfaceUnderstanding

/// A cook time said out loud, as the digits to type.
nonisolated struct CookTime: Equatable {
    var digits: String
    var spoken: String

    /// `seconds` the way a microwave takes it: minutes, then two digits of
    /// seconds, with no zero in front. 5 seconds is 5, 90 is 1, 3, 0, 10 minutes
    /// is 1, 0, 0, 0. `nil` under a second or past 99:59, all four digits hold.
    init?(seconds: Int) {
        guard (1...5999).contains(seconds) else { return nil }
        let (minutes, rest) = seconds.quotientAndRemainder(dividingBy: 60)
        func count(_ n: Int, _ unit: String) -> String? { n == 0 ? nil : "\(n) \(unit)\(n == 1 ? "" : "s")" }
        digits = minutes == 0 ? "\(rest)" : "\(minutes)" + String(format: "%02d", rest)
        spoken = seconds == 90 ? "minute and a half"
            : [count(minutes, "minute"), count(rest, "second")].compactMap { $0 }.joined(separator: " ")
    }

    /// The cook time in `request`, or `nil` if there isn't exactly one.
    ///
    /// Works on whole words, so "12 minutes" is not "2 minutes". A second number
    /// or unit anywhere in the sentence ("2 or 3 minutes", "5 seconds then 2
    /// minutes") means we didn't understand it, so it's `nil`, not a guess. So is
    /// a number with no unit: "cook for 5" could be seconds or minutes.
    static func parse(_ request: String) -> CookTime? {
        let said = words(in: request)
        guard !said.contains(where: otherKeys.contains) else { return nil }
        let sentence = " \(said.joined(separator: " ")) "
        for (pattern, seconds) in forms {
            guard let regex = try? Regex(" \(pattern) "), let match = sentence.firstMatch(of: regex) else { continue }
            let rest = "\(sentence[..<match.range.lowerBound]) \(sentence[match.range.upperBound...])"
            let saysMore = rest.split(separator: " ").contains { word in
                word.contains(where: \.isNumber) || units.contains(String(word))
            }
            // "a", or no number before "minutes and a half", is one.
            let numbers = match.output.dropFirst().map { $0.substring.flatMap { Int($0) } ?? 1 }
            return saysMore ? nil : seconds(numbers).flatMap(CookTime.init(seconds:))
        }
        return nil
    }

    /// Whether `request` has any amount of time or number in it, known or not. The
    /// plan server got 1:30 wrong again on Monday with no warning, so these stay on
    /// the phone. "One" spelled out counts too: the server planned "cook for one" as
    /// 1, 0, 0, so "the popcorn one" stays on the phone as well.
    static func mentionsATime(_ request: String) -> Bool {
        request.contains(where: \.isNumber) || words(in: request).contains { word in
            units.contains(word) || word.contains(where: \.isNumber)
        }
    }

    /// The cook times a scan checks the panel for before it says Ready: the demo's
    /// 1:30, and 2:00 and 0:30. Any other time's keys are checked when it's asked for.
    static let checkedAtScan: [CookTime] = [90, 120, 30].compactMap(CookTime.init(seconds:))

    /// The ways to say one cook time, each with the seconds its numbers make. Most
    /// words first, so "a minute 30 seconds" is never just "30 seconds".
    private static let forms: [(pattern: String, seconds: @Sendable ([Int]) -> Int?)] = [
        (#"([0-9]{1,2}):([0-9]{2})"#, { $0[1] < 60 ? $0[0] * 60 + $0[1] : nil }),
        (#"([0-9]{1,4}|a) minutes (?:and )?([0-9]{1,2})(?: seconds)?"#, { $0[1] < 60 ? $0[0] * 60 + $0[1] : nil }),
        (#"(?:([0-9]{1,4}|a) )?minutes and a half"#, { $0[0] * 60 + 30 }),
        (#"([0-9]{1,4})(?: and (?:a|1) half| (?:and )?1/2|\.5| point 5) minutes"#, { $0[0] * 60 + 30 }),
        (#"(?:half a|a half|half) minutes"#, { _ in 30 }),
        (#"([0-9]{1,4}) seconds"#, { $0[0] }),
        (#"([0-9]{1,4}|a) minutes"#, { $0[0] * 60 }),
        // "One thirty" with no unit, as the recognizer writes it.
        (#"1 ?30"#, { _ in 90 }),
    ]

    /// These mean a different key: "add 30 seconds" is Add 30 Sec, and "set a
    /// timer for 2 minutes" or "don't cook for 2 minutes" shouldn't cook anything.
    private static let otherKeys: Set<String> = [
        "add", "plus", "+", "more", "extra", "another",
        "timer", "clock", "defrost", "popcorn", "power", "delay", "am", "pm",
        "stop", "cancel", "pause", "don't", "don’t", "not", "minus", "off", "wait",
    ]

    private static let units: Set<String> = ["seconds", "minutes", "hour", "hours", "half", "quarter"]

    private static let spellings: [String: String] = [
        "sec": "seconds", "secs": "seconds", "second": "seconds",
        "min": "minutes", "mins": "minutes", "minute": "minutes", "an": "a",
        "zero": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6",
        "seven": "7", "eight": "8", "nine": "9", "ten": "10", "eleven": "11", "twelve": "12",
        "thirteen": "13", "fourteen": "14", "fifteen": "15", "sixteen": "16", "seventeen": "17",
        "eighteen": "18", "nineteen": "19", "twenty": "20", "thirty": "30", "forty": "40",
        "fifty": "50", "sixty": "60", "seventy": "70", "eighty": "80", "ninety": "90", "hundred": "100",
    ]

    private static let tens: Set<String> = ["twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]

    /// Lowercase words with their edge punctuation gone, spelled one way. The
    /// recognizer writes "One minute, 30 seconds." and "130." "Forty five" and
    /// "forty-five" are 45, but "one thirty" stays 1 30.
    private static func words(in text: String) -> [String] {
        let split = text.lowercased()
            .replacingOccurrences(of: "½", with: " 1/2")
            .split { $0.isWhitespace || $0 == "-" || $0 == "," }
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .filter { !$0.isEmpty }
        var said: [String] = []
        for (i, word) in split.enumerated() {
            if i > 0, tens.contains(split[i - 1]), let ones = spellings[word].flatMap({ Int($0) }), (1...9).contains(ones),
               let ten = Int(said[said.count - 1]) {
                said[said.count - 1] = "\(ten + ones)"
            } else if let dot = word.firstIndex(of: "."), let whole = spellings[String(word[..<dot])] {
                said.append(whole + word[dot...])  // "One.5 minutes."
            } else {
                said.append(spellings[word] ?? word)
            }
        }
        return said
    }
}

/// The keys to press for a cook time, in order.
nonisolated struct CookTimePlan: Equatable {
    struct Step: Equatable {
        /// What to call the key out loud. Not its label, which may be "Start/Pause"
        /// or "START sosec." off a real scan.
        var name: String
        var button: SurfaceMap.Button
    }

    /// What can come of a request with a cook time in it.
    enum Outcome: Equatable {
        case plan(CookTimePlan)
        /// Nothing to guide to: a key we need isn't on the map, or the keys
        /// aren't safe to press in that order. Says which.
        case missing(String)
    }

    var steps: [Step]
    var say: String
    /// The number keys are tapped, not pressed: on this panel holding one starts
    /// Express Cook.
    var tapsNumbers = false

    func progress(at index: Int) -> String {
        "Step \(index + 1) of \(steps.count): \(steps[index].name)"
    }

    /// How a cook time is typed on a panel. The phone's plans, the server's plans
    /// and the scan's "Ready." all go by this one decision.
    enum Entry: Equatable {
        /// Time Cook, the digits, then Start: the Magic Chef, where a number
        /// pressed first starts Express Cook. Also a panel that shows it has Time
        /// Cook when the key itself wasn't read clearly, so a plan asks for a rescan.
        case timeCook
        /// The digits, then Start: no Time Cook key, and a tap on a number doesn't
        /// cook. `because` is what showed it, a label or the presenter's switch.
        case numbersFirst(because: String)
        /// No Time Cook key, and nothing shows a number is safe to press first.
        case noTimeCook

        var needsTimeCook: Bool {
            if case .numbersFirst = self { false } else { true }
        }

        /// For the trace.
        var name: String {
            switch self {
            case .timeCook: "Time Cook"
            case .numbersFirst(let because): "numbers first (\(because))"
            case .noTimeCook: "no Time Cook key"
            }
        }
    }

    /// How `map` types a cook time, in this order:
    /// 1. Time and Cook on one label: the panel has Time Cook. One clear key
    ///    is pressed first; a label like "Time Cook TART", or two of them, gets
    ///    "I can't find Time Cook. Scan again." from the plan.
    /// 2. An explicit numbers-first override allows digits followed by Start.
    /// 3. In automatic mode, labels like Kitchen Timer and Add 30 Sec suggest
    ///    that the scan missed Time Cook. Labels such as Sound suggest numbers first.
    /// 4. With no clues, nil allows the numbers-first fallback and false disables it.
    ///
    /// Express Cook alone counts for nothing either way: both panels print it.
    static func entry(on map: SurfaceMap, numbersFirst: Bool? = false) -> Entry {
        let labels = map.buttons.compactMap(\.label)
        if labels.contains(where: hasTimeCookWords) { return .timeCook }
        if numbersFirst == true { return .numbersFirst(because: "switch") }
        if labels.contains(where: isMagicChefOnly) { return .timeCook }
        if let label = labels.first(where: showsNumbersFirst) { return .numbersFirst(because: label) }
        return numbersFirst == nil ? .numbersFirst(because: "fallback") : .noTimeCook
    }

    /// The plan for `request` on `map`. `nil` if it has no cook time, so it can
    /// go on to the one-button lookup.
    ///
    /// The keys depend on `entry(on:numbersFirst:)`. On a panel with Express Cook,
    /// like the demo Magic Chef, a number pressed first can start cooking, so Time
    /// Cook is first there, and without one clear Time Cook key there's no plan.
    static func make(for request: String, in map: SurfaceMap, numbersFirst: Bool? = false) -> Outcome? {
        guard let time = CookTime.parse(request) else { return nil }
        let entry = Self.entry(on: map, numbersFirst: numbersFirst)
        let names = (entry.needsTimeCook ? ["Time Cook"] : []) + time.digits.map(String.init) + ["Start"]
        let steps = names.compactMap { name in key(named: name, in: map).map { Step(name: name, button: $0) } }
        guard steps.count == names.count else {
            var missing: [String] = []
            for name in names where key(named: name, in: map) == nil && !missing.contains(name) {
                missing.append(name)
            }
            // Scanning again can't add a key the panel doesn't have.
            if entry == .noTimeCook, missing == ["Time Cook"] { return .missing(noTimeCookKey) }
            return .missing(noClearKey(for: missing))
        }
        let heading = time.spoken.prefix(1).uppercased() + time.spoken.dropFirst()
        return .plan(CookTimePlan(steps: steps, say: "\(heading): \(names.joined(separator: ", ")).",
                                  tapsNumbers: !entry.needsTimeCook))
    }

    /// A panel with no Time Cook key and nothing to show a number is safe to press first.
    static let noTimeCookKey = "No Time Cook key here, so I won't type a time."

    /// Every key the cook times a scan checks for press, in the order they're pressed.
    static let cookTimeKeys: [String] = {
        var keys = ["Time Cook"]
        for digit in CookTime.checkedAtScan.flatMap(\.digits).map(String.init) where !keys.contains(digit) {
            keys.append(digit)
        }
        return keys + ["Start"]
    }()

    /// The keys in `cookTimeKeys` that `map` has no one clear key for, leaving out
    /// Time Cook where the panel types numbers first. Empty means every cook time
    /// a scan checks for can be guided on it.
    static func missingKeys(in map: SurfaceMap, numbersFirst: Bool? = false) -> [String] {
        let needed = entry(on: map, numbersFirst: numbersFirst).needsTimeCook
            ? cookTimeKeys : cookTimeKeys.filter { $0 != "Time Cook" }
        return needed.filter { key(named: $0, in: map) == nil }
    }

    /// Whether `map` has one clear key for every step of a minute and a half,
    /// the demo's cook time. A missing 2 (only 2:00 needs it) isn't a reason to
    /// scan again; a missing 1 is, even though 0:30 could still be guided.
    static func canGuideACookTime(on map: SurfaceMap, numbersFirst: Bool? = false) -> Bool {
        let missing = missingKeys(in: map, numbersFirst: numbersFirst)
        return !(["Time Cook", "Start", "1", "3", "0"]).contains(where: missing.contains)
    }

    /// The one key a plan step called `name` goes to: Time Cook, Start, or the
    /// key labelled with exactly that digit.
    static func key(named name: String, in map: SurfaceMap) -> SurfaceMap.Button? {
        switch name {
        case "Time Cook": only(in: map, where: isTimeCook)
        case "Start": TargetMatcher().match("start", in: map)?.button
        default: only(in: map) { $0.trimmingCharacters(in: .whitespacesAndNewlines) == name }
        }
    }

    static func noClearKey(for names: [String]) -> String {
        "I can't find \(names.formatted(.list(type: .and))). Scan again."
    }

    /// The one button whose label passes `test`. Two of them would be a guess.
    static func only(in map: SurfaceMap, where test: (String) -> Bool) -> SurfaceMap.Button? {
        let found = map.buttons.filter { $0.label.map(test) ?? false }
        return found.count == 1 ? found[0] : nil
    }

    /// Its words are exactly time and cook. "Time Defrost Express Cook 2" is
    /// several keys read as one.
    static func isTimeCook(_ label: String) -> Bool {
        let words = label.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return words.count == 2 && Set(words) == ["time", "cook"]
    }

    /// Time and cook anywhere on it, even run into other words: "Time Cook TART",
    /// "Time Defrost Express Cook 2". Erring this way only refuses more.
    static func hasTimeCookWords(_ label: String) -> Bool {
        let text = label.lowercased()
        return text.contains("time") && text.contains("cook")
    }

    /// A key the Magic Chef has and the Demo Day microwave doesn't. Spaces don't
    /// count, since a scan can lose them: "Add30Sec".
    static func isMagicChefOnly(_ label: String) -> Bool {
        let text = label.lowercased().filter { $0.isLetter || $0.isNumber }
        return ["kitchen", "dinner", "frozen", "potato", "pizza", "add30", "30sec", "memory", "weight"].contains(where: text.contains)
    }

    /// A label only a panel where a tap on a number doesn't cook has: a Sound or
    /// Leftovers key, or the "Hold for Express Cook" line over its numbers. "Hold
    /// 3 sec" on another panel isn't one.
    static func showsNumbersFirst(_ label: String) -> Bool {
        let words = Set(label.lowercased().split { !$0.isLetter }.map(String.init))
        return !words.isDisjoint(with: ["sound", "leftovers", "leftover"])
            || words.contains("hold") && !words.isDisjoint(with: ["express", "cook"])
    }
}

#if DEBUG
extension CookTimePlan {
    /// Where Developer tools keeps the presenter's "Panel has no Time Cook" switch.
    static let numbersFirstKey = "panelHasNoTimeCook"
    static let numbersFirstOverrideKey = "overrideCookKeyDetection"
    static let numbersFirstOverrideDefault = true
}
#endif

/// The word that moves a plan on to its next key.
nonisolated enum NextWord {
    static func isIn(_ text: String) -> Bool {
        text.lowercased().split { !$0.isLetter }.contains("next")
    }
}
