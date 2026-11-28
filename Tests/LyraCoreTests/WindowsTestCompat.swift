#if os(Windows)
// Windows has no Objective-C autorelease pools; objects are released by plain ARC, so running the body
// directly gives the same observable lifetime the tests rely on.
func autoreleasepool<T>(_ body: () throws -> T) rethrows -> T { try body() }
#endif
