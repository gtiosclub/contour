/// What a tap on the open camera area does, between the status at the top and the
/// bottom tray: the first tap scans, and once a panel is scanned a tap is the
/// microphone, so nobody has to find either button. Kept apart from the view so
/// the rules can be tested without a phone.
nonisolated enum CameraAreaTap: String, Equatable {
    case scan, listen, none

    /// - Parameters:
    ///   - available: the camera is up and the main button isn't Retry camera.
    ///   - inPlan: a cook time is being walked key by key. The mic is already
    ///     listening for "next" then, and the mic button would end the plan, so a
    ///     tap does nothing. Guiding to one key, a tap still does what the mic
    ///     button does.
    static func action(available: Bool, scanning: Bool, scanned: Bool,
                       listening: Bool, busy: Bool, inPlan: Bool) -> CameraAreaTap {
        guard available, !scanning, !inPlan else { return .none }
        // A second tap stops listening, as the mic button does.
        if listening { return .listen }
        // Working on a request: the main button would cancel it.
        if busy { return .none }
        return scanned ? .listen : .scan
    }
}
