import Foundation
import Testing

/// Which requests the ad and tracker blocker cancels.
struct ContentBlockingTests {
    let list: Set<String> = ["doubleclick.net", "tracker.example", "ads.news.com"]

    @Test func blocksListedDomainsAndTheirSubdomains() {
        #expect(ContentBlocking.blocks("doubleclick.net", from: "nytimes.com", list: list, allowedSites: []))
        #expect(ContentBlocking.blocks("stats.g.doubleclick.net", from: "www.nytimes.com", list: list, allowedSites: []))
        #expect(ContentBlocking.blocks("Pixel.Tracker.Example", from: "shop.com", list: list, allowedSites: []))
    }

    @Test func letsOtherDomainsThrough() {
        #expect(!ContentBlocking.blocks("cdn.nytimes.com", from: "nytimes.com", list: list, allowedSites: []))
        #expect(!ContentBlocking.blocks("notdoubleclick.net", from: "nytimes.com", list: list, allowedSites: []))
        #expect(!ContentBlocking.blocks("news.com", from: "shop.com", list: list, allowedSites: []))
    }

    @Test func aSitesOwnRequestsAreNeverBlocked() {
        #expect(!ContentBlocking.blocks("ads.news.com", from: "www.news.com", list: list, allowedSites: []))
        #expect(!ContentBlocking.blocks("doubleclick.net", from: "doubleclick.net", list: list, allowedSites: []))
    }

    @Test func allowedSitesLoadEverything() {
        #expect(!ContentBlocking.blocks("doubleclick.net", from: "www.nytimes.com", list: list, allowedSites: ["nytimes.com"]))
        #expect(ContentBlocking.blocks("doubleclick.net", from: "www.wsj.com", list: list, allowedSites: ["nytimes.com"]))
    }

    @Test func anExceptionCoversItsSubdomainsButNotSiblingSites() {
        #expect(ContentBlocking.exceptionKey(for: "www.CNN.com") == "cnn.com")
        #expect(ContentBlocking.isAllowed("edition.cnn.com", in: ["cnn.com"]))
        #expect(ContentBlocking.isAllowed("foo.github.io", in: ["foo.github.io"]))
        #expect(!ContentBlocking.isAllowed("bar.github.io", in: ["foo.github.io"]))
        #expect(!ContentBlocking.isAllowed("notcnn.com", in: ["cnn.com"]))
        #expect(ContentBlocking.blocks("doubleclick.net", from: "bar.github.io", list: list, allowedSites: ["foo.github.io"]))
    }

    @Test func siteKeepsCountryCodeSuffixes() {
        #expect(ContentBlocking.site(of: "news.bbc.co.uk") == "bbc.co.uk")
        #expect(ContentBlocking.site(of: "www.Example.com") == "example.com")
        #expect(ContentBlocking.site(of: "localhost") == "localhost")
    }

    @Test func rejectsErrorPagesAndShortLists() {
        let good = (0..<1500).map { "host\($0).example.com" }.joined(separator: "\n")
        #expect(ContentBlocking.isValidList("# Title: list\n" + good))
        #expect(!ContentBlocking.isValidList("<html><body>Rate limited</body></html>"))
        #expect(!ContentBlocking.isValidList("a.com\nb.com"))
    }
}
