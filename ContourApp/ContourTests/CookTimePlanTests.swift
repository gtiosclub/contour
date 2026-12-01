//
//  CookTimePlanTests.swift
//  ContourTests
//
//  Throwaway multi-step demo: cook times said out loud, and the keys they turn
//  into on labels the way our microwaves read.
//

import ContourCore
import Testing
@testable import ContourApp

private func map(_ labels: [String?]) -> SurfaceMap {
    SurfaceMap(buttons: labels.enumerated().map { i, label in
        SurfaceMap.Button(label: label, bounds: PanelRect(x: Double(i) * 0.03, y: 0, width: 0.02, height: 0.1),
                          confidence: 1)
    }, confidence: 1)
}

/// The labels of "hand-labelled microwave-01.jpg".
private let microwave01 = map([
    "Time Cook", "Defrost Weight/Time", "Add 30 Sec", "Power", "Clock", "Kitchen Timer", "Popcorn", "Potato",
    "Pizza", "Frozen Vegetable", "Beverage", "Dinner Plate", "1", "2", "3", "4", "5", "6", "7", "8", "9",
    "Cancel/Off", "0", "Start/Pause",
])

/// The same panel with no Time Cook key, and a key that has a 1 in it.
private let noTimeCook = map([
    "Add 1 Min", "Add 30 Sec", "Popcorn", "1", "2", "3", "4", "5", "6", "7", "8", "9", "Cancel/Off", "0", "Start/Pause",
])

/// That panel with its Time Cook key.
private let addOneMin = map([
    "Time Cook", "Add 1 Min", "Add 30 Sec", "Popcorn", "1", "2", "3", "4", "5", "6", "7", "8", "9", "Cancel/Off", "0",
    "Start/Pause",
])

/// The Demo Day microwave's keys, with no Time Cook and nothing to show a tap
/// on a number is safe.
private let newPanelKeys = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "Stop", "0", "Start"]

/// The Demo Day microwave read whole: two Defrost keys, a Sound key, and the
/// line over its numbers. A quick tap on a number doesn't cook there.
private let newPanel = map([
    "Popcorn", "Beverage", "Leftovers", "Defrost", "Power Level", "Defrost", "Clock", "Timer", "Sound",
    "Hold for Express Cook",
] + newPanelKeys)

private let newPanelBare = map(newPanelKeys)

private func plan(_ request: String, on panel: SurfaceMap = microwave01, numbersFirst: Bool? = false) throws -> CookTimePlan {
    guard case .plan(let plan) = try #require(CookTimePlan.make(for: request, in: panel, numbersFirst: numbersFirst)) else {
        Issue.record("no plan for \(request)")
        throw CancellationError()
    }
    return plan
}

private func missing(_ request: String, on panel: SurfaceMap, numbersFirst: Bool? = false) throws -> String {
    guard case .missing(let sentence) = try #require(CookTimePlan.make(for: request, in: panel, numbersFirst: numbersFirst)) else {
        Issue.record("a plan for \(request)")
        throw CancellationError()
    }
    return sentence
}

@Suite("Cook times said out loud")
struct CookTimeTests {
    // The first group is what the phone's on-device transcriber wrote when fed
    // these sentences in a synthetic voice on a Mac. Not recorded on a phone.
    @Test("a minute and a half types 1, 3, 0", arguments: [
        "Cook for a minute and a half.", "A minute and a half.", "90 seconds.", "Cook for 90 seconds.",
        "One and a half minutes.", "One minute, 30 seconds.", "One minute 30 seconds.", "130.", "1.5 minutes.",
        "One.5 minutes.",
        "Can you cook this for 90 seconds, please?",
        "cook for a minute and a half", "one minute and a half", "minute and a half", "ninety seconds", "90 sec",
        "90 secs", "90 second", "cook for ninety seconds", "1 and a half minutes", "one and one half minutes",
        "1 1/2 minutes", "1½ minutes", "one point five minutes", "1 minute 30 seconds", "one minute thirty seconds",
        "a minute and thirty seconds", "a minute thirty", "1 minute and 30", "1:30", "cook for 1:30", "one thirty",
        "one-thirty", "microwave my soup for a minute and a half",
    ])
    func minuteAndAHalf(request: String) {
        #expect(CookTime.parse(request)?.digits == "130")
    }

    @Test("two minutes types 2, 0, 0", arguments: [
        "Two minutes.", "2 minutes", "2 minute", "2 min", "2 mins", "two minute", "two-minute", "cook for two minutes",
        "Heat it for 2 minutes, please.", "2:00",
    ])
    func twoMinutes(request: String) {
        #expect(CookTime.parse(request)?.digits == "200")
    }

    @Test("thirty seconds types 3, 0", arguments: [
        "30 seconds.", "Cook for 30 seconds.", "Half a minute.", "thirty seconds", "thirty second", "30 sec", "30 secs",
        "thirty-second", "half minute", "a half minute", "0:30", "start for 30 seconds",
    ])
    func thirtySeconds(request: String) {
        #expect(CookTime.parse(request)?.digits == "30")
    }

    @Test("any one clear time types as minutes, then two digits of seconds", arguments: [
        ("5 seconds", "5"), ("cook for five seconds", "5"), ("5 sec", "5"), ("Cook for 5 seconds.", "5"),
        ("45 seconds", "45"), ("forty-five seconds", "45"), ("forty five seconds", "45"), ("twenty-five secs", "25"),
        ("2 seconds", "2"), ("one second", "1"),
        ("1 minute", "100"), ("a minute", "100"), ("Cook for a minute.", "100"), ("one minute", "100"),
        ("1 minute 15 seconds", "115"), ("a minute and fifteen seconds", "115"), ("one minute forty five", "145"),
        ("75 seconds", "115"), ("130 seconds", "210"), ("230 seconds", "350"),
        ("3 minutes", "300"), ("10 minutes", "1000"), ("12 minutes", "1200"), ("22 minutes", "2200"),
        ("twenty two minutes", "2200"), ("30 minutes", "3000"), ("90 minutes", "9000"), ("99 minutes 59 seconds", "9959"),
        ("2 minutes and 30 seconds", "230"), ("two and a half minutes", "230"), ("2 minutes and a half", "230"),
        ("2.5 minutes", "230"), ("0:05", "5"), ("1:45", "145"), ("cook for 1:45", "145"), ("10:00", "1000"),
    ])
    func anyTime(request: String, digits: String) {
        #expect(CookTime.parse(request)?.digits == digits)
    }

    @Test("no cook time we know, so no plan", arguments: [
        "", "start", "Start.", "press start please", "popcorn", "five", "cook", "time cook", "cook for", "next",
        // Cut off, two times, or a time that's out of range. Never the nearest one.
        " and a half", "2 or 3 minutes", "1 or 2 minutes", "an hour and a half", "half an hour",
        "thirty seconds and two minutes", "5 seconds then 2 minutes", "five seconds or ten seconds",
        "0 seconds", "0:00", "100 minutes", "6000 seconds", "12345 seconds", "99 minutes 60 seconds", "1:60", "100:00",
        "1.3 minutes",
        // A number with no unit: 5 seconds or 5 minutes?
        "cook for 5", "5", "cook for 45", "cook for 90", "90",
    ])
    func noCookTime(request: String) {
        #expect(CookTime.parse(request) == nil)
    }

    @Test("it says the time back plainly", arguments: [
        ("5 seconds", "5 seconds"), ("one second", "1 second"), ("forty-five seconds", "45 seconds"),
        ("a minute", "1 minute"), ("2 minutes", "2 minutes"), ("75 seconds", "1 minute 15 seconds"),
        ("90 seconds", "minute and a half"), ("10 minutes", "10 minutes"), ("2 minutes 1 second", "2 minutes 1 second"),
    ])
    func spoken(request: String, spoken: String) {
        #expect(CookTime.parse(request)?.spoken == spoken)
    }

    @Test("what it says back is heard as the same time")
    func spokenRoundTrips() {
        for seconds in Array(1...130) + [599, 600, 601, 3599, 5940, 5999] {
            let time = CookTime(seconds: seconds)
            #expect(time != nil && time.flatMap { CookTime.parse($0.spoken) } == time, "\(seconds) s")
        }
    }

    @Test("a sentence that means another key isn't a cook time", arguments: [
        "add 30 seconds", "Add 30 sec", "plus thirty seconds", "+ 30 seconds", "30 more seconds", "another 30 seconds",
        "extra 30 seconds", "set a timer for 2 minutes", "kitchen timer 30 seconds", "defrost for 2 minutes",
        "popcorn for 2 minutes", "power level 2 for 2 minutes", "set the clock to 1:30", "delay start 2 minutes",
        "1:30 pm",
        "stop after 30 seconds", "cancel 30 seconds", "pause for 30 seconds", "don't cook for 2 minutes",
        "don’t cook for 2 minutes", "do not cook for 2 minutes", "minus 30 seconds", "take off 30 seconds", "wait 2 minutes",
    ])
    func otherKeys(request: String) {
        #expect(CookTime.parse(request) == nil)
    }
}

@Suite("The keys for a cook time")
struct CookTimePlanTests {
    @Test("hand-labelled microwave-01.jpg: Time Cook first, then the digits, then Start", arguments: [
        ("cook for a minute and a half", ["Time Cook", "1", "3", "0", "Start"]),
        ("90 seconds", ["Time Cook", "1", "3", "0", "Start"]),
        ("2 minutes", ["Time Cook", "2", "0", "0", "Start"]),
        ("30 seconds", ["Time Cook", "3", "0", "Start"]),
        ("5 seconds", ["Time Cook", "5", "Start"]),
        ("1 minute 15 seconds", ["Time Cook", "1", "1", "5", "Start"]),
    ])
    func onMicrowave01(request: String, names: [String]) throws {
        let plan = try plan(request)
        #expect(plan.steps.map(\.name) == names)
        #expect(plan.steps.first?.button.label == "Time Cook")
        #expect(plan.steps.last?.button.label == "Start/Pause")
        for step in plan.steps.dropFirst().dropLast() { #expect(step.button.label == step.name) }
    }

    @Test("a panel without Time Cook gets no plan: with Express Cook, a number pressed first can start cooking",
          arguments: ["cook for a minute and a half", "2 minutes", "30 seconds"])
    func withoutTimeCook(request: String) throws {
        #expect(try missing(request, on: noTimeCook) == CookTimePlan.noClearKey(for: ["Time Cook"]))
    }

    @Test("\"1\" means the key that says 1, never Add 1 Min")
    func digitIsExact() throws {
        #expect(try plan("90 seconds", on: addOneMin).steps[1].button.label == "1")
        #expect(try missing("90 seconds", on: map(["Time Cook", "Add 1 Min", "3", "0", "Start"])) == CookTimePlan.noClearKey(for: ["1"]))
    }

    @Test("a repeated digit is two steps on the same button")
    func repeatedDigit() throws {
        let steps = try plan("2 minutes").steps
        #expect(steps[2].name == "0" && steps[3].name == "0")
        #expect(steps[2].button.id == steps[3].button.id)
    }

    @Test("a missing digit: nothing to guide to, and it says which")
    func missingDigit() throws {
        let sentence = try missing("cook for a minute and a half", on: map(["Time Cook", "1", "0", "Start"]))
        #expect(sentence.contains("3"))
        #expect(!sentence.contains("1"))
    }

    @Test("a missing digit is named once, even when it's needed twice")
    func missingDigitOnce() throws {
        let sentence = try missing("2 minutes", on: map(["Time Cook", "2", "Start"]))
        #expect(sentence == "I can't find 0. Scan again.")
    }

    @Test("a missing Start: nothing to guide to, and it says which")
    func missingStart() throws {
        let sentence = try missing("30 seconds", on: map(["Time Cook", "3", "0", "Delay Start"]))
        #expect(sentence == CookTimePlan.noClearKey(for: ["Start"]))
        #expect(try missing("30 seconds", on: map(["Time Cook", "3", "Start"])) == CookTimePlan.noClearKey(for: ["0"]))
        #expect(try missing("30 seconds", on: map(["3"])) == CookTimePlan.noClearKey(for: ["Time Cook", "0", "Start"]))
    }

    @Test("two keys that both read as a digit, or as Start, would be a guess")
    func duplicates() throws {
        #expect(try missing("30 seconds", on: map(["Time Cook", "3", "3", "0", "Start"])).contains("find 3."))
        #expect(try missing("30 seconds", on: map(["Time Cook", "3", "0", "Start", "START"])).contains("find Start."))
    }

    @Test("only words exactly time and cook count as Time Cook: with both on the label, the panel has one, so scan again",
          arguments: ["Time Defrost Express Cook 2", "Time Cook 2"])
    func notTimeCook(label: String) throws {
        #expect(try missing("30 seconds", on: map([label, "3", "0", "Start"])) == CookTimePlan.noClearKey(for: ["Time Cook"]))
    }

    @Test("only words exactly time and cook count as Time Cook: without both, no time is typed at all",
          arguments: ["Time Defrost", "Express Cook", "Express Cook 2", "Time", "Cook", "Time tefrosF"])
    func notTimeCookWords(label: String) throws {
        #expect(try missing("30 seconds", on: map([label, "3", "0", "Start"])) == CookTimePlan.noTimeCookKey)
    }

    @Test("Time Cook in either order and any case", arguments: ["Time Cook", "Cook Time", "TIME COOK", "cook/time"])
    func timeCook(label: String) throws {
        let plan = try plan("30 seconds", on: map([label, "3", "0", "Start"]))
        #expect(plan.steps.first?.button.label == label)
        #expect(plan.steps.first?.name == "Time Cook")
    }

    @Test("two Time Cook keys would be a guess, so it's treated as missing, and says so")
    func twoTimeCooks() throws {
        #expect(try missing("30 seconds", on: map(["Time Cook", "Cook Time", "3", "0", "Start"]))
                == CookTimePlan.noClearKey(for: ["Time Cook"]))
    }

    @Test("Start is called Start out loud, whatever a real scan read it as",
          arguments: ["Start", "START", "START sosec.", "Start Pause", "Start/Pause", "Start/+30 Sec"])
    func startName(label: String) throws {
        let step = try #require(try plan("30 seconds", on: map(["Time Cook", "3", "0", label])).steps.last)
        #expect(step.name == "Start")
        #expect(step.button.label == label)
    }

    @Test("progress names the step and the key")
    func progress() throws {
        let plan = try plan("cook for a minute and a half")
        #expect(plan.progress(at: 0) == "Step 1 of 5: Time Cook")
        #expect(plan.progress(at: 1) == "Step 2 of 5: 1")
        #expect(plan.progress(at: 4) == "Step 5 of 5: Start")
    }

    @Test("what it says up front is the time and the keys, so a misheard time can be stopped")
    func saysTheTime() throws {
        #expect(try plan("90 seconds").say == "Minute and a half: Time Cook, 1, 3, 0, Start.")
        #expect(try plan("2 minutes").say == "2 minutes: Time Cook, 2, 0, 0, Start.")
    }

    @Test("the keys every cook time needs, in the order they're pressed")
    func cookTimeKeys() {
        #expect(CookTimePlan.cookTimeKeys == ["Time Cook", "1", "3", "0", "2", "Start"])
        #expect(CookTimePlan.missingKeys(in: microwave01).isEmpty)
        #expect(CookTimePlan.missingKeys(in: noTimeCook) == ["Time Cook"])
        #expect(CookTimePlan.missingKeys(in: map(["Time Cook", "1", "3", "0", "Delay Start"])) == ["2", "Start"])
        #expect(CookTimePlan.missingKeys(in: .empty) == CookTimePlan.cookTimeKeys)
        #expect(CookTimePlan.canGuideACookTime(on: microwave01))
        #expect(CookTimePlan.canGuideACookTime(on: map(["Time Cook", "1", "3", "0", "Start"])), "1:30 and 0:30 need no 2")
        #expect(!CookTimePlan.canGuideACookTime(on: map(["Time Cook", "1", "3", "0", "Delay Start"])), "No Start")
        #expect(!CookTimePlan.canGuideACookTime(on: map(["Time Cook", "3", "0", "Start"])), "0:30 alone isn't the demo's 1:30")
        #expect(!CookTimePlan.canGuideACookTime(on: noTimeCook))
        #expect(!CookTimePlan.canGuideACookTime(on: .empty))
    }

    @Test("no missing keys means every cook time makes a plan, and a missing key means one doesn't", arguments: [
        microwave01, noTimeCook, addOneMin, map(["Time Cook", "1", "3", "0", "Start"]),
        map(["Time Cook", "1", "2", "3", "0", "Start"]), map(["Time Cook", "1", "2", "3", "0", "0", "Start"]),
        map(["Time Cook", "Cook Time", "1", "2", "3", "0", "Start"]), map(["1", "2", "3", "0", "Start"]), .empty,
        newPanel, newPanelBare, map(newPanelKeys + ["Sound"]), map(newPanelKeys.filter { $0 != "2" } + ["Sound"]),
        map(newPanelKeys.filter { $0 != "Start" } + ["Leftovers"]), map(newPanelKeys + ["Sound", "Kitchen Timer"]),
        map(newPanelKeys + ["Sound", "Time Cook TART"]), map(newPanelKeys + ["Sound", "Time Cook"]),
    ])
    func missingKeysAgreeWithPlans(panel: SurfaceMap) {
        // With the presenter's switch off, and on.
        for numbersFirst in [false, true] {
            let plans = CookTime.checkedAtScan.map { CookTimePlan.make(for: $0.spoken, in: panel, numbersFirst: numbersFirst) }
            let allPlan = plans.allSatisfy { if case .plan = $0 { true } else { false } }
            #expect(CookTimePlan.missingKeys(in: panel, numbersFirst: numbersFirst).isEmpty == allPlan)
        }
    }

    @Test("a request with no cook time falls through to the one-button lookup", arguments: [
        ("start", "Start/Pause"), ("press start please", "Start/Pause"), ("popcorn", "Popcorn"),
        ("add 30 seconds", "Add 30 Sec"), ("plus thirty seconds", "Add 30 Sec"), ("five", "5"),
    ])
    func fallsThrough(request: String, label: String) {
        #expect(CookTimePlan.make(for: request, in: microwave01) == nil)
        #expect(ButtonLookup.button(for: request, in: microwave01)?.label == label)
    }
}

@Suite("Cook times on a panel with no Time Cook")
struct NumbersFirstTests {
    @Test("the Demo Day microwave: the digits, then Start", arguments: [
        ("cook for a minute and a half", ["1", "3", "0", "Start"]),
        ("90 seconds", ["1", "3", "0", "Start"]),
        ("2 minutes", ["2", "0", "0", "Start"]),
        ("30 seconds", ["3", "0", "Start"]),
        ("5 seconds", ["5", "Start"]),
        ("forty-five seconds", ["4", "5", "Start"]),
        ("10 minutes", ["1", "0", "0", "0", "Start"]),
    ])
    func onNewPanel(request: String, names: [String]) throws {
        let plan = try plan(request, on: newPanel)
        #expect(plan.steps.map(\.name) == names)
        for step in plan.steps { #expect(step.button.label == step.name) }
        #expect(plan.tapsNumbers)
    }

    @Test("what it says up front, and the steps, have no Time Cook in them")
    func saysTheKeys() throws {
        #expect(try plan("2 minutes", on: newPanel).say == "2 minutes: 2, 0, 0, Start.")
        #expect(try plan("5 seconds", on: newPanel).say == "5 seconds: 5, Start.")
        #expect(try plan("75 seconds", on: newPanel).say == "1 minute 15 seconds: 1, 1, 5, Start.")
        let plan = try plan("cook for a minute and a half", on: newPanel)
        #expect(plan.say == "Minute and a half: 1, 3, 0, Start.")
        #expect(plan.progress(at: 0) == "Step 1 of 4: 1")
        #expect(plan.progress(at: 3) == "Step 4 of 4: Start")
    }

    @Test("any one label only that panel has is enough", arguments: [
        "Sound", "Leftovers", "LEFTOVER", "Hold for Express Cook", "HOLD FOR EXPRESS", "Hold for Cook",
    ])
    func oneSign(label: String) throws {
        let panel = map(newPanelKeys + [label])
        #expect(CookTimePlan.entry(on: panel) == .numbersFirst(because: label))
        #expect(try plan("90 seconds", on: panel).steps.map(\.name) == ["1", "3", "0", "Start"])
    }

    @Test("labels both panels could have show nothing, so no time is typed", arguments: [
        "Express Cook", "Hold 3 sec", "Clock", "Timer", "Popcorn", "Beverage", "Defrost", "Power Level", "Stop",
    ])
    func noSign(label: String) throws {
        let panel = map(newPanelKeys + [label])
        #expect(CookTimePlan.entry(on: panel) == .noTimeCook)
        #expect(try missing("90 seconds", on: panel) == CookTimePlan.noTimeCookKey)
    }

    @Test("with nothing to show it, no time is typed, unless the presenter's switch says so")
    func theSwitch() throws {
        #expect(try missing("cook for a minute and a half", on: newPanelBare) == CookTimePlan.noTimeCookKey)
        #expect(CookTimePlan.entry(on: newPanelBare, numbersFirst: true) == .numbersFirst(because: "switch"))
        let plan = try plan("cook for a minute and a half", on: newPanelBare, numbersFirst: true)
        #expect(plan.say == "Minute and a half: 1, 3, 0, Start.")
    }

    @Test("Magic Chef labels require Time Cook in automatic mode but allow an explicit override", arguments: [
        "Kitchen Timer", "Add 30 Sec", "Add30Sec", "30 SEC", "Dinner Plate", "Frozen Vegetable", "Potato", "Pizza",
        "Memory", "Weight Defrost",
    ])
    func magicChefKey(label: String) throws {
        let panel = map(newPanelKeys + ["Sound", "Hold for Express Cook", label])
        #expect(CookTimePlan.entry(on: panel, numbersFirst: nil) == .timeCook)
        #expect(try missing("30 seconds", on: panel, numbersFirst: nil) == CookTimePlan.noClearKey(for: ["Time Cook"]))
        #expect(CookTimePlan.missingKeys(in: panel, numbersFirst: nil) == ["Time Cook"])
        #expect(try plan("30 seconds", on: panel, numbersFirst: true).steps.map(\.name) == ["3", "0", "Start"])
        #expect(CookTimePlan.missingKeys(in: panel, numbersFirst: true).isEmpty)
    }

    @Test("time and cook on any label mean the panel has Time Cook, so scan again, past any sign or the switch",
          arguments: ["Time Cook TART", "Time Defrost Express Cook 2", "TimeCook"])
    func timeCookWords(label: String) throws {
        let panel = map(newPanelKeys + ["Sound", label])
        #expect(CookTimePlan.entry(on: panel, numbersFirst: true) == .timeCook)
        #expect(try missing("30 seconds", on: panel, numbersFirst: true) == CookTimePlan.noClearKey(for: ["Time Cook"]))
        let two = map(newPanelKeys + ["Sound", "Time Cook", "Cook Time"])
        #expect(try missing("30 seconds", on: two, numbersFirst: true) == CookTimePlan.noClearKey(for: ["Time Cook"]))
    }

    @Test("one clear Time Cook key is always pressed first, whatever else the panel shows")
    func timeCookWins() throws {
        #expect(try plan("90 seconds", on: microwave01, numbersFirst: true).say == "Minute and a half: Time Cook, 1, 3, 0, Start.")
        // Automatic mode still asks for a missed Time Cook key on the Magic Chef.
        #expect(try missing("30 seconds", on: noTimeCook, numbersFirst: nil) == CookTimePlan.noClearKey(for: ["Time Cook"]))
        let plan = try plan("90 seconds", on: map(newPanelKeys + ["Sound", "Time Cook"]), numbersFirst: true)
        #expect(plan.steps.map(\.name) == ["Time Cook", "1", "3", "0", "Start"])
        #expect(!plan.tapsNumbers)
    }

    @Test("a key the plan needs that wasn't read: scan again, naming it and not Time Cook")
    func missingKey() throws {
        let panel = map(newPanelKeys.filter { $0 != "3" } + ["Sound"])
        #expect(try missing("90 seconds", on: panel) == "I can't find 3. Scan again.")
        // Only the time asked for: a panel that's Ready for 1:30 can still be missing the 5.
        let noFive = map(newPanelKeys.filter { $0 != "5" } + ["Sound"])
        #expect(CookTimePlan.canGuideACookTime(on: noFive))
        #expect(try missing("5 seconds", on: noFive) == "I can't find 5. Scan again.")
        // Missing more than Time Cook on a panel that shows nothing: a rescan can still help.
        #expect(try missing("30 seconds", on: map(["3"])) == CookTimePlan.noClearKey(for: ["Time Cook", "0", "Start"]))
    }

    @Test("the keys a panel needs depend on how it types a time")
    func keysNeeded() {
        #expect(CookTimePlan.missingKeys(in: newPanel).isEmpty)
        #expect(CookTimePlan.canGuideACookTime(on: newPanel))
        #expect(CookTimePlan.missingKeys(in: newPanelBare) == ["Time Cook"])
        #expect(!CookTimePlan.canGuideACookTime(on: newPanelBare))
        #expect(CookTimePlan.missingKeys(in: newPanelBare, numbersFirst: true).isEmpty)
        #expect(CookTimePlan.canGuideACookTime(on: newPanelBare, numbersFirst: true))
        #expect(CookTimePlan.missingKeys(in: map(newPanelKeys.filter { $0 != "1" } + ["Sound"])) == ["1"])
        #expect(CookTimePlan.missingKeys(in: map(["1", "3", "0", "Start", "Leftovers"])) == ["2"])
        #expect(CookTimePlan.canGuideACookTime(on: map(["1", "3", "0", "Start", "Leftovers"])), "1:30 needs no 2")
    }
}

@Suite("Whole sentences in the one-button lookup")
struct WholeSentenceLookupTests {
    // Known cost of hearing the whole sentence. Today's early stop matched these on
    // the word "start". Now they get "I don't see", and the user says it again.
    @Test("extra words the lookup doesn't know are no longer ignored",
          arguments: ["start now", "start the microwave"])
    func extraWords(request: String) {
        #expect(CookTimePlan.make(for: request, in: microwave01) == nil)
        #expect(ButtonLookup.button(for: request, in: microwave01) == nil)
    }

    @Test("what the transcriber writes for a single word still finds the key",
          arguments: [("Start.", "Start/Pause"), ("Press start, please.", "Start/Pause"), ("Add 30 seconds.", "Add 30 Sec")])
    func transcribed(request: String, label: String) {
        #expect(CookTimePlan.make(for: request, in: microwave01) == nil)
        #expect(ButtonLookup.button(for: request, in: microwave01)?.label == label)
    }
}

@Suite("Hearing next")
struct NextWordTests {
    @Test("the word next, however it's written", arguments: ["next", "Next.", "NEXT", "okay next please", "next, please"])
    func heard(text: String) {
        #expect(NextWord.isIn(text))
    }

    @Test("not next", arguments: ["", "text", "nexus", "nextdoor", "start", "Target reached", "Stop. Hold here."])
    func notHeard(text: String) {
        #expect(!NextWord.isIn(text))
    }
}
