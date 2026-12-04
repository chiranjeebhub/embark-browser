import Foundation
import Testing

struct FaviconLinksTests {
    @Test func findsIconLinksNearestSixtyFourFirst() {
        let html = """
        <html><head>
        <link rel="stylesheet" href="/app.css">
        <link rel="icon" type="image/png" sizes="16x16" href="/icons/16.png">
        <link REL='shortcut icon' href='/favicon.ico'>
        <link rel="apple-touch-icon" sizes="180x180" href="https://cdn.example.com/touch.png">
        <link href="/icons/64.png" sizes="64x64" rel="icon">
        </head></html>
        """
        #expect(FaviconLinks.hrefs(in: html) == ["/icons/64.png", "/favicon.ico", "/icons/16.png", "https://cdn.example.com/touch.png"])
    }

    @Test func ignoresPagesWithoutIcons() {
        #expect(FaviconLinks.hrefs(in: "<link rel=\"preload\" href=\"/a.js\"><p>hi</p>").isEmpty)
    }
}
