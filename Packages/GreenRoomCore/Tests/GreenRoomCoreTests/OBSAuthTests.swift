@testable import GreenRoomCore
import Testing

struct OBSAuthTests {
    // Expected values come from Python's hashlib, not from this code:
    //   base64(sha256((base64(sha256((password + salt).encode())) + challenge).encode()))

    @Test func answersTheChallengeFromTheProtocolDocument() {
        let answer = OBSAuth.response(
            password: "supersecretpassword", salt: "lM1GncleQOaCu9lT1yeUZhFYnqhsLLP1G5lAGo3ixaI=",
            challenge: "+IxH4CnCiqpX1rM9scsNynZzbOe4KhDeYcTNS3PDaeY="
        )
        #expect(answer == "1Ct943GAT+6YQUUX47Ia/ncufilbe6+oD6lY+5kaCu4=")
    }

    @Test func hashesPasswordsThatAreNotPlainASCIIAsUTF8() {
        let answer = OBSAuth.response(password: "green room ✓ pässword", salt: "c2FsdA==", challenge: "Y2hhbGxlbmdl")
        #expect(answer == "dcsVhxdS2c3iN0A7qWQZZnqjxVt66DkpuNmhfHx7feo=")
    }
}
