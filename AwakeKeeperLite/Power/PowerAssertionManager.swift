import Foundation
import IOKit.pwr_mgt
import os

/// Owns a single IOKit power assertion and creates or releases it on demand.
@MainActor
final class PowerAssertionManager {
    let type: String
    let reason: String

    private var assertionID = IOPMAssertionID(kIOPMNullAssertionID)
    private let log = AppInfo.logger("PowerAssertion")

    init(type: String, reason: String) {
        self.type = type
        self.reason = reason
    }

    var isActive: Bool {
        assertionID != IOPMAssertionID(kIOPMNullAssertionID)
    }

    /// Creates the assertion if it is not already held. Returns whether it is held afterwards.
    @discardableResult
    func activate() -> Bool {
        guard !isActive else { return true }

        let properties: [String: Any] = [
            kIOPMAssertionTypeKey: type,
            kIOPMAssertionNameKey: reason,
            kIOPMAssertionLevelKey: Int(kIOPMAssertionLevelOn),
        ]
        var newID = IOPMAssertionID(kIOPMNullAssertionID)
        let result = IOPMAssertionCreateWithProperties(properties as CFDictionary, &newID)
        guard result == kIOReturnSuccess else {
            log.error("Assertion request failed type=\(self.type, privacy: .public) code=\(result)")
            return false
        }

        assertionID = newID
        log.info("Assertion created type=\(self.type, privacy: .public) id=\(newID)")
        return true
    }

    func release() {
        guard isActive else { return }

        let result = IOPMAssertionRelease(assertionID)
        if result != kIOReturnSuccess {
            log.error("Assertion release returned a failure code id=\(self.assertionID) code=\(result)")
        }
        assertionID = IOPMAssertionID(kIOPMNullAssertionID)
        log.info("Assertion released type=\(self.type, privacy: .public)")
    }
}
