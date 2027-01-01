import XCTest
@testable import StoryTray

final class AddressTests: XCTestCase {
    func testAllowedMediaAddresses() {
        for address in [
            "https://media.example.com/a.jpg", "HTTPS://media.example.com/a.jpg", "http://localhost/a.jpg",
            "http://localhost:8080/a.jpg", "http://127.0.0.1:3000/a.jpg", "http://10.0.2.2/a.jpg",
            "http://10.0.2.2:8081?f=a",
        ] {
            XCTAssertNotNil(AddressRules.mediaURL(address), address)
        }
    }

    func testRefusedMediaAddresses() {
        for address in [
            "http://media.example.com/a.jpg", "http://localhost@other.com/a.jpg", "http://localhost:80@other.com/a.jpg",
            "http://localhost\\@other.com/a.jpg", "http://localhost.other.com/a.jpg", "http://127.0.0.1.other.com/a.jpg",
            "http://10.0.2.20/a.jpg", "http://192.168.0.5/a.jpg", "http://other.com/http://localhost/a.jpg",
            "file:///etc/hosts", "data:image/png;base64,AAAA", "javascript:alert(1)", "https:///a.jpg",
            " https://media.example.com/a.jpg", "/a.jpg", "",
        ] {
            XCTAssertNil(AddressRules.mediaURL(address), address)
        }
        XCTAssertNil(AddressRules.mediaURL(42))
        XCTAssertNil(AddressRules.mediaURL(nil))
    }

    func testOnlyWebLinks() {
        XCTAssertNotNil(AddressRules.linkURL("https://example.com/x"))
        XCTAssertNotNil(AddressRules.linkURL("http://example.com/x"))
        for link in ["myapp://open", "javascript:alert(1)", "tel:123", "mailto:a", "intent://x", "file:///a", "", " https://example.com"] {
            XCTAssertNil(AddressRules.linkURL(link), link)
        }
        XCTAssertNil(AddressRules.linkURL(nil))
    }

    func testAppLinksNeedAListedType() {
        XCTAssertNil(AddressRules.buttonURL("myapp://open", schemes: []))
        for entry in ["myapp", "MYAPP", "myapp:", "myapp://"] {
            XCTAssertEqual(AddressRules.buttonURL("MyApp://open/1?a=2", schemes: [entry])?.absoluteString,
                           "MyApp://open/1?a=2", entry)
        }
        XCTAssertNotNil(AddressRules.buttonURL("tel:123", schemes: ["tel"]))
        for link in ["other://open", "myapp", "myapp:", "myapp://a b", "myapp://a\n", "myapp://\u{0}",
                     "myapp://x\u{7f}", " myapp://x", "1app://x", "my app://x", "", "myappx://open"] {
            XCTAssertNil(AddressRules.buttonURL(link, schemes: ["myapp", "1app", "my app"]), link)
        }
        XCTAssertNil(AddressRules.buttonURL(nil, schemes: ["myapp"]))
    }

    func testRefusedTypesStayRefusedWhenListed() {
        let refused = ["javascript", "data", "file", "blob", "about", "content", "intent"]
        for scheme in refused {
            XCTAssertNil(AddressRules.buttonURL("\(scheme):x", schemes: refused), scheme)
            XCTAssertNil(AddressRules.buttonURL("\(scheme.uppercased()):x", schemes: refused), scheme)
        }
    }

    func testListingWebTypesChangesNothing() {
        let schemes = ["http", "https"]
        XCTAssertNotNil(AddressRules.buttonURL("https://example.com/x", schemes: []))
        for link in ["https://name@example.com", "https:x", "http://", "https:///path"] {
            XCTAssertNil(AddressRules.buttonURL(link, schemes: schemes), link)
        }
    }
}
