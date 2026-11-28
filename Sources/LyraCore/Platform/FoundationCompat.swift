#if os(Windows)
import Foundation

// Windows-only Foundation gaps. Compiles to nothing on macOS.

extension NSNumber {
    /// True when this number came from a JSON `true`/`false`. Replaces the Darwin
    /// `CFGetTypeID(n) == CFBooleanGetTypeID()` check, which swift-corelibs-foundation does not expose.
    var lyraIsBoolean: Bool {
        String(cString: objCType) == "c"
    }
}
#endif
