#if os(Windows)
// Windows has no Objective-C autorelease pools; objects are released by plain ARC, so running the body
// directly gives the same observable lifetime the tests rely on.
func autoreleasepool<T>(_ body: () throws -> T) rethrows -> T { try body() }
#endif

#if os(Windows)
import XCTest

// swift-corelibs-xctest on Windows traps ("Could not cast value of type ... @MainActor ...") while SwiftPM's generated
// test manifest builds its method table for main-actor XCTestCase classes, unless the first table entry is an async test
// (which SwiftPM wraps in `asyncTest`, giving the table the plain nonisolated type). Test names sort alphabetically, so
// this empty async test, named to sort first, is that entry. It asserts nothing and exists only on Windows.
extension AIDJDecisionLogTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension AIDJGenreHarnessTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension AIDJSetPlannerTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension AIDJTransitionAdvisorTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension AIDJSessionTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension AIDJSessionIntegrationTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension AIDJInstantStartTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension CandidateRankerTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension QueueModelTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension AutopilotAdviceKeyTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension TutorialCatalogTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension TutorialNarrationTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension TutorialSessionTests { func test0WindowsDiscoveryAnchor() async throws {} }
#endif
