import Testing
@testable import MarinerKit

@Suite("Playback state machine")
struct PlaybackStateMachineTests {
    @Test("loads through loading and ready, ignoring invalid early ready events")
    func transitions() {
        var machine = PlaybackStateMachine()
        #expect(machine.phase == .idle)
        #expect(!machine.authExpired)

        machine.apply(.itemReady)
        #expect(machine.phase == .idle)

        machine.apply(.beginLoading)
        #expect(machine.phase == .loading)

        machine.apply(.loading)
        #expect(machine.phase == .loading)

        machine.apply(.itemReady)
        #expect(machine.phase == .ready)
        #expect(machine.phase.isReady)

        machine.apply(.loading)
        #expect(machine.phase == .loading)
    }

    @Test("failures are terminal until a new load begins")
    func failures() {
        var machine = PlaybackStateMachine()
        machine.apply(.beginLoading)
        machine.apply(.fail("network down"))
        #expect(machine.phase == .failed("network down"))
        #expect(machine.phase.failureMessage == "network down")

        machine.apply(.itemReady)
        #expect(machine.phase == .failed("network down"))
        machine.apply(.authExpired)
        #expect(machine.phase == .failed("network down"))
        #expect(machine.authExpired)
        #expect(machine.phase.failureMessage == "network down")

        machine.apply(.beginLoading)
        #expect(machine.phase == .loading)
        #expect(!machine.authExpired)

        machine.apply(.itemReady)
        #expect(machine.phase == .ready)
        #expect(machine.phase.failureMessage == nil)
    }

    @Test("unauthorized failure marks auth expiry and resets on new load")
    func unauthorized() {
        var machine = PlaybackStateMachine()
        machine.apply(.beginLoading)
        machine.apply(.unauthorized("session expired"))
        #expect(machine.phase == .failed("session expired"))
        #expect(machine.authExpired)

        machine.apply(.beginLoading)
        #expect(machine.phase == .loading)
        #expect(!machine.authExpired)

        machine.apply(.authExpired)
        #expect(machine.authExpired)
        #expect(machine.phase == .loading)

        machine.apply(.reset)
        #expect(machine.phase == .idle)
        #expect(!machine.authExpired)
    }

    @Test("ended transitions are explicit")
    func ended() {
        var machine = PlaybackStateMachine()
        machine.apply(.beginLoading)
        machine.apply(.itemReady)
        machine.apply(.end)
        #expect(machine.phase == .ended)
        #expect(!machine.phase.isReady)

        machine.apply(.itemReady)
        #expect(machine.phase == .ended)
    }
}
