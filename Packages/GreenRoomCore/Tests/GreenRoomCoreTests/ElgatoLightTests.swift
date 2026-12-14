import Foundation
@testable import GreenRoomCore
import Testing

struct ElgatoLightTests {
    /// Answers with a canned response and remembers what was asked.
    final class FakeLight: @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [HTTPRequest] = []
        var requests: [HTTPRequest] { lock.withLock { asked } }

        func record(_ request: HTTPRequest) {
            lock.withLock { asked.append(request) }
        }

        func client(status: Int = 200, body: String) -> ElgatoHTTPClient {
            ElgatoHTTPClient(host: "192.168.1.20:9123") { request in
                self.record(request)
                return HTTPResponse(status: status, body: Data(body.utf8))
            }
        }
    }

    static let lightsBody = #"{"numberOfLights":1,"lights":[{"on":1,"brightness":20,"temperature":213}]}"#

    @Test func readsTheStateALightSends() async throws {
        let light = FakeLight()
        let state = try await light.client(body: Self.lightsBody).state()
        #expect(state == ElgatoLightState(isOn: true, brightness: 20, temperature: 213))
        #expect(light.requests.map(\.method) == ["GET"])
        #expect(light.requests.map(\.path) == ["/elgato/lights"])
    }

    @Test func readsALightThatIsOffAndOneWithNoTemperature() throws {
        let off = try JSONDecoder().decode(
            ElgatoLightState.self, from: Data(#"{"on":0,"brightness":3,"temperature":344}"#.utf8)
        )
        #expect(off == ElgatoLightState(isOn: false, brightness: 3, temperature: 344))
        // A Light Strip showing a color sends hue and saturation instead.
        let strip = try JSONDecoder().decode(
            ElgatoLightState.self, from: Data(#"{"on":1,"hue":12.0,"saturation":50.0,"brightness":40}"#.utf8)
        )
        #expect(strip == ElgatoLightState(isOn: true, brightness: 40, temperature: nil))
    }

    @Test func sendsOnAsANumberAndKeepsValuesInsideTheLightsRange() async throws {
        let light = FakeLight()
        let wanted = ElgatoLightState(isOn: true, brightness: 150, temperature: 100)
        _ = try await light.client(body: Self.lightsBody).set(wanted)
        let request = try #require(light.requests.first)
        #expect(request.method == "PUT" && request.path == "/elgato/lights")
        #expect(request.contentType == "application/json")
        let body = try #require(request.body)
        #expect(String(bytes: body, encoding: .utf8)?.contains(#""on":1"#) == true)
        let sent = try JSONDecoder().decode(ElgatoLights.self, from: body)
        #expect(sent.numberOfLights == 1)
        #expect(sent.lights == [ElgatoLightState(isOn: true, brightness: 100, temperature: 143)])
        // The other ends of both ranges.
        let low = ElgatoLightState(isOn: false, brightness: 0, temperature: 900).clamped
        #expect(low == ElgatoLightState(isOn: false, brightness: 3, temperature: 344))
    }

    @Test func returnsWhatTheLightSaysItDidNotWhatWasAsked() async throws {
        let answered = try await FakeLight().client(body: Self.lightsBody)
            .set(ElgatoLightState(isOn: true, brightness: 55, temperature: 200))
        #expect(answered.brightness == 20)
    }

    @Test func convertsKelvinToTheLightsScaleAndBack() {
        #expect(ElgatoLightState.temperature(kelvin: 7000) == 143)
        #expect(ElgatoLightState.temperature(kelvin: 4500) == 222)
        #expect(ElgatoLightState.temperature(kelvin: 2900) == 344)
        // Past either end stays at that end. Cooler is the lower number.
        #expect(ElgatoLightState.temperature(kelvin: 10_000) == 143)
        #expect(ElgatoLightState.temperature(kelvin: 2000) == 344)
        #expect(ElgatoLightState.temperature(kelvin: 0) == 344)
        #expect(ElgatoLightState.kelvin(temperature: 143) == 7000)
        #expect(ElgatoLightState.kelvin(temperature: 222) == 4500)
        #expect(ElgatoLightState.kelvin(temperature: 344) == 2900)
    }

    @Test func describesASettingInPercentAndKelvin() {
        #expect(ElgatoLightState(isOn: true, brightness: 40, temperature: 222).setting.text == "On · 40% · 4500 K")
        #expect(ElgatoLightState(isOn: true, brightness: 40, temperature: nil).setting.text == "On · 40%")
        #expect(ElgatoLightState(isOn: false, brightness: 40, temperature: 222).setting.text == "Off")
    }

    @Test func readsNameAndModelAndNothingThatIdentifiesTheDevice() async throws {
        let body = """
            {"productName":"Elgato Key Light Air","hardwareBoardType":200,"firmwareBuildNumber":195,\
            "firmwareVersion":"1.0.3","serialNumber":"CW00K0A00000","displayName":"Desk left",\
            "macAddress":"AA:BB:CC:DD:EE:FF","features":["lights"]}
            """
        let light = FakeLight()
        let info = try await light.client(body: body).info()
        #expect(info == ElgatoAccessoryInfo(productName: "Elgato Key Light Air", displayName: "Desk left"))
        #expect(light.requests.map(\.path) == ["/elgato/accessory-info"])
        // A light nobody has named sends an empty name, and old firmware sends none.
        let unnamed = try await FakeLight().client(body: #"{"productName":"Elgato Key Light"}"#).info()
        #expect(unnamed.displayName.isEmpty)
    }

    @Test func reportsErrorsAndAnswersItCannotRead() async {
        await #expect(throws: ElgatoError.status(500)) {
            _ = try await FakeLight().client(status: 500, body: Self.lightsBody).state()
        }
        await #expect(throws: ElgatoError.unreadable) {
            _ = try await FakeLight().client(body: "<html>").state()
        }
        await #expect(throws: ElgatoError.unreadable) {
            _ = try await FakeLight().client(body: #"{"numberOfLights":0,"lights":[]}"#).state()
        }
    }

    @Test func readsAHostTypedByHand() {
        #expect(ElgatoAddress("192.168.1.20") == ElgatoAddress(host: "192.168.1.20", port: 9123))
        #expect(ElgatoAddress(" key-light.local:8080 ") == ElgatoAddress(host: "key-light.local", port: 8080))
        #expect(ElgatoAddress("[fe80::1]:9000") == ElgatoAddress(host: "fe80::1", port: 9000))
        // Bare IPv6 has more than one colon, so none of them is the port.
        #expect(ElgatoAddress("fe80::1") == ElgatoAddress(host: "fe80::1", port: 9123))
        #expect(ElgatoAddress("") == nil)
        #expect(ElgatoAddress("light:port") == nil)
        #expect(ElgatoAddress("light:0") == nil)
        #expect(ElgatoAddress("light:70000") == nil)
        #expect(ElgatoAddress("http://light") == nil)
        #expect(ElgatoAddress("[fe80::1") == nil)
    }

    @Test func writesTheHostHeaderForNamesAndBothKindsOfAddress() {
        #expect(ElgatoAddress(host: "192.168.1.20").authority == "192.168.1.20:9123")
        #expect(ElgatoAddress(host: "fe80::1", port: 9000).authority == "[fe80::1]:9000")
        // The interface a link-local address belongs to isn't part of a Host header.
        #expect(ElgatoAddress(host: "fe80::1%en0").authority == "[fe80::1]:9123")
    }

    @Test func namesALightByWhatItsOwnerCalledItOrElseItsModel() {
        let named = ElgatoAccessoryInfo(productName: "Elgato Key Light", displayName: "Desk left")
        #expect(LightListing.name(info: named) == "Desk left")
        let unnamed = ElgatoAccessoryInfo(productName: "Elgato Key Light", displayName: " ")
        #expect(LightListing.name(info: unnamed) == "Elgato Key Light")
    }

    @Test func numbersLightsThatShareANameSoEachCanBeAskedFor() {
        let names = ["Elgato Key Light", "Desk", "Elgato Key Light", "elgato key light"]
        let numbered = ["Elgato Key Light", "Desk", "Elgato Key Light 2", "elgato key light 3"]
        #expect(LightListing.distinct(names) == numbered)
        #expect(LightListing.distinct([]).isEmpty)
    }

    @Test func asksTheLightForItsStateWhenAChangeIsAnsweredWithNothing() async throws {
        let light = FakeLight()
        let client = ElgatoHTTPClient(host: "192.168.1.20:9123") { request in
            light.record(request)
            return HTTPResponse(status: 200, body: request.method == "PUT" ? Data() : Data(Self.lightsBody.utf8))
        }
        let answered = try await client.set(ElgatoLightState(isOn: true, brightness: 55, temperature: 200))
        #expect(answered.brightness == 20)
        #expect(light.requests.map(\.method) == ["PUT", "GET"])
        // An error is still an error, not a reason to ask again.
        await #expect(throws: ElgatoError.status(400)) {
            _ = try await FakeLight().client(status: 400, body: "").set(answered)
        }
    }

    @Test func findsLightsByNameWithoutCaringAboutCapitals() {
        let names = ["Desk left", "Desk right"]
        #expect(names.filter { LightListing.name($0, matches: "ALL") } == names)
        #expect(names.filter { LightListing.name($0, matches: "desk RIGHT") } == ["Desk right"])
        #expect(names.filter { LightListing.name($0, matches: "Couch") }.isEmpty)
    }

    @Test func listsALightAsJSONWithEverydayUnits() throws {
        let listing = LightListing(
            name: "Desk left", model: "Elgato Key Light",
            state: ElgatoLightState(isOn: true, brightness: 40, temperature: 222)
        )
        let json = try #require(String(bytes: JSONEncoder().encode(listing), encoding: .utf8))
        for part in [#""name":"Desk left""#, #""on":true"#, #""brightness":40"#, #""kelvin":4500"#] {
            #expect(json.contains(part))
        }
    }

    @Test func changesOnlyWhatWasAskedFor() {
        let state = ElgatoLightState(isOn: false, brightness: 40, temperature: 222)
        #expect(LightChange(brightness: 60).applied(to: state)
            == ElgatoLightState(isOn: false, brightness: 60, temperature: 222))
        #expect(LightChange(kelvin: 5600, isOn: true).applied(to: state)
            == ElgatoLightState(isOn: true, brightness: 40, temperature: 179))
        #expect(LightChange(brightness: 500).applied(to: state).brightness == 100)
        #expect(LightChange().isEmpty && !LightChange(isOn: false).isEmpty)
    }
}
