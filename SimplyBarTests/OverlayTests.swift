import Foundation
import Testing

/// The sampling rule of the overlay window (issue #1, docs/overlay-proposal.md): it reads RAM and GPU straight
/// from the monitor, so it asks for those two modules only, and only while it is shown.
struct OverlayTests {
    @Test func overlayPaceFollowsTheShownFlagAndTheModulesItReads() {
        // On: the pace is the interval it shows.
        #expect(Sampling.overlayPace(shown: true, reads: true, interval: 10) == 10)
        // Off, or a module the overlay does not read (CPU, network, disk…): nothing asked.
        #expect(Sampling.overlayPace(shown: false, reads: true, interval: 10) == nil)
        #expect(Sampling.overlayPace(shown: true, reads: false, interval: 10) == nil)
    }

    @Test func overlayPaceStaysInsideTheOfferedRange() {
        // The settings clamp the interval to `Sampling.intervals`; the ends of that range are the pace bounds.
        let bounds = Sampling.intervals
        #expect(Sampling.overlayPace(shown: true, reads: true, interval: bounds.first!) == TimeInterval(bounds.first!))
        #expect(Sampling.overlayPace(shown: true, reads: true, interval: bounds.last!) == TimeInterval(bounds.last!))
    }
}
