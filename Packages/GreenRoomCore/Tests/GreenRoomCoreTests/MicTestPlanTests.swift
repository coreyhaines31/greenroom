import Foundation
@testable import GreenRoomCore
import Testing

struct MicTestPlanTests {
    static func mic(_ name: String, _ transport: Transport = .usb, id: String? = nil) -> Device {
        Device(id: id ?? "id-\(name)", name: name, kind: .microphone, transport: transport)
    }

    let builtIn = mic("MacBook Pro Microphone", .builtIn)
    let shure = mic("Shure MV7")
    let lapel = mic("Lapel mic")
    let airPods = mic("AirPods Pro", .bluetooth)
    let phone = mic("Corey's iPhone Microphone", .continuity)

    var all: [Device] { [airPods, phone, lapel, builtIn, shure] }

    @Test func bluetoothAndIPhoneMicsAreNotOpenedUnasked() {
        #expect(builtIn.isSafeToOpenUnasked && shure.isSafeToOpenUnasked)
        #expect(!airPods.isSafeToOpenUnasked && !phone.isSafeToOpenUnasked)
        #expect(Self.mic("Loopback", .virtual).isSafeToOpenUnasked)
    }

    @Test func recordsEverySafeMicInOneTakeByDefault() throws {
        let plan = try MicTestPlan.make(mics: all)
        #expect(plan.takes == [[lapel, builtIn, shure]])
    }

    @Test func leavesHiddenMicsOutByDefault() throws {
        let plan = try MicTestPlan.make(mics: all, hidden: [lapel.id])
        #expect(plan.takes == [[builtIn, shure]])
    }

    @Test func aNamedHeadsetGetsATakeOfItsOwnAfterTheOthers() throws {
        let plan = try MicTestPlan.make(mics: all, requested: ["airpods pro", "Shure MV7", "Lapel mic"])
        #expect(plan.takes == [[shure, lapel], [airPods]])
        #expect(plan.mics == [shure, lapel, airPods])
    }

    @Test func everyHeadsetAndPhoneRecordsAlone() throws {
        let plan = try MicTestPlan.make(mics: all, requested: ["AirPods Pro", "Corey's iPhone Microphone"])
        #expect(plan.takes == [[airPods], [phone]])
    }

    @Test func matchesNamesWithoutCaseAndIgnoresSpacesAroundCommas() throws {
        let plan = try MicTestPlan.make(mics: all, requested: [" SHURE mv7", "lapel MIC ", ""])
        #expect(plan.takes == [[shure, lapel]])
    }

    @Test func namingAHiddenMicRecordsIt() throws {
        let plan = try MicTestPlan.make(mics: all, hidden: [lapel.id], requested: ["Lapel mic"])
        #expect(plan.takes == [[lapel]])
    }

    @Test func aNameGivenTwiceRecordsOnce() throws {
        let plan = try MicTestPlan.make(mics: all, requested: ["Shure MV7", "shure mv7"])
        #expect(plan.takes == [[shure]])
    }

    @Test func twoMicsWithOneNameAreBothRecorded() throws {
        let twin = Self.mic("Shure MV7", id: "second")
        let plan = try MicTestPlan.make(mics: all + [twin], requested: ["Shure MV7"])
        #expect(plan.takes == [[shure, twin]])
    }

    @Test func sequentialGivesEveryMicItsOwnTake() throws {
        let named = ["Shure MV7", "AirPods Pro", "Lapel mic"]
        let plan = try MicTestPlan.make(mics: all, requested: named, sequential: true)
        #expect(plan.takes == [[shure], [airPods], [lapel]])
        let byDefault = try MicTestPlan.make(mics: all, sequential: true)
        #expect(byDefault.takes == [[lapel], [builtIn], [shure]])
    }

    @Test func anUnknownNameSaysWhatIsConnected() {
        #expect(throws: MicTestPlan.Problem.unknown(name: "Rode", connected: all.map(\.name))) {
            try MicTestPlan.make(mics: all, requested: ["Shure MV7", "Rode"])
        }
    }

    @Test func nothingSafeToRecordIsAProblemNotAnEmptyTest() {
        #expect(throws: MicTestPlan.Problem.noMics) { try MicTestPlan.make(mics: [airPods, phone]) }
        #expect(throws: MicTestPlan.Problem.noMics) { try MicTestPlan.make(mics: []) }
        #expect(throws: MicTestPlan.Problem.noMics) { try MicTestPlan.make(mics: [shure], hidden: [shure.id]) }
    }
}
