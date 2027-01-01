import StickCore
import Testing

private let wifi = NetworkState(isUsable: true, interface: "en0")
private let cellular = NetworkState(isUsable: true, interface: "pdp_ip0")
private let offline = NetworkState(isUsable: false, interface: nil)

@Suite("Network changes")
struct NetworkStateTests {
    @Test("The first reading ends nothing")
    func firstReading() {
        #expect(!wifi.endsSessions(after: nil))
        #expect(!offline.endsSessions(after: nil))
    }

    @Test("The same network ends nothing")
    func sameNetwork() {
        #expect(!wifi.endsSessions(after: wifi))
        #expect(!offline.endsSessions(after: offline))
    }

    @Test("Going offline and coming back, as with airplane mode, end sessions")
    func offlineAndBack() {
        #expect(offline.endsSessions(after: wifi))
        #expect(wifi.endsSessions(after: offline))
    }

    @Test("Moving between Wi-Fi and cellular ends sessions")
    func interfaceChange() {
        #expect(cellular.endsSessions(after: wifi))
        #expect(wifi.endsSessions(after: cellular))
    }

    @Test("A change while offline ends nothing more")
    func changeWhileOffline() {
        let otherOffline = NetworkState(isUsable: false, interface: "en0")
        #expect(!otherOffline.endsSessions(after: offline))
    }
}
