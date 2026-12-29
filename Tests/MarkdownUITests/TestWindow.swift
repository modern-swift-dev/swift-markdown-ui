#if os(macOS)
    import AppKit

    /// A window that leaves nothing behind when a test is done with it.
    ///
    /// AppKit's window animations leave a hidden window with the window server until the process exits.
    /// Thousands of windows stall the window server, which ends the login session. A test that makes
    /// windows in a loop also has to run the main run loop briefly on each pass, so they are removed.
    final class TestWindow: NSWindow {
        override var animationBehavior: AnimationBehavior {
            get { .none }
            set {}
        }
    }
#endif
