import Foundation
import XCTest
@testable import EchoelCore

final class StudioWebPageTests: XCTestCase {
    private func read(_ text: String, _ mime: String = "text/html",
                      source: String = "https://example.org/studio/") throws -> StudioWebPage {
        try StudioWebPage.read(text, mime: mime, source: XCTUnwrap(URL(string: source)))
    }

    func testReadsVisibleTextWithoutActivatingMarkup() throws {
        let page = try read("""
        <!doctype html><html><head><TITLE>Sound &amp; Sea</TITLE>
        <meta NAME="description" content="Mix &gt; Studio"><link href='/studio/' rel='canonical'>
        <style>.secret { color: red }</style><script>1 < 3; '<a href="/bad">bad</a>'</script>
        </head><body><!-- unrelated --><h1>Live</h1><p>First line</p><p>Next line.</p>
        <a href="./next">Next</a><a href="/studio/next">Again</a><img alt="" src="/image">
        <iframe src='https://example.org'>hidden</iframe></body></html>
        """, "TEXT/HTML; charset=utf-8")
        XCTAssertEqual(page.title, "Sound & Sea")
        XCTAssertEqual(page.summary, "Mix > Studio")
        XCTAssertTrue(page.text.contains("First line\nNext line."))
        for hidden in ["secret", "bad", "unrelated", "hidden"] { XCTAssertFalse(page.text.contains(hidden)) }
        XCTAssertEqual(page.links, ["https://example.org/studio/next"])
        XCTAssertTrue(page.issues.isEmpty)
    }

    func testDiagnosticsAndInertLinks() throws {
        let page = try read("""
        <meta name=robots content='follow, NOINDEX'>
        <img src='/photo'><h1>1</h1><h1>2</h1>
        <a href='http://example.org'>http</a><a href='//127.0.0.1/p'>ip</a>
        <a href='https://user:pass@example.org/x'>private</a><a href='/q?key=123'>query</a>
        <a href='#frag'>fragment</a><a href='javascript:alert(0)'>action</a>
        <a href='//server.local'>local</a><a href='https://example.org:8080/a'>port</a>
        <a href='/public'>public</a>
        """)
        XCTAssertEqual(page.links, ["https://example.org/public"])
        for term in ["Seitentitel", "Beschreibung", "Hauptüberschrift", "Indexierung", "Kanonische", "alt-Attribut"] {
            XCTAssertTrue(page.issues.contains { $0.contains(term) }, term)
        }
        XCTAssertFalse(page.text.contains("key=123"))
    }

    func testBaseAddressAndRawTextDoNotCreateFalseNavigation() throws {
        let relative = try read("""
        <base href="https://media.example.org/sets/"><base href="https://other.example.org/">
        <script>const text = '</script_extra><a href="hidden">HIDDEN</a>';</script>
        <a href="one">Open</a><a href="/two">Next</a>
        """)
        XCTAssertEqual(relative.links, ["https://media.example.org/sets/one", "https://media.example.org/two"])
        XCTAssertFalse(relative.text.contains("HIDDEN"))
        let blocked = try read("""
        <base href="http://localhost/"><a href="one">Ambiguous</a><a href="https://example.org/set">Safe</a>
        """)
        XCTAssertEqual(blocked.links, ["https://example.org/set"])
        XCTAssertTrue(blocked.issues.contains { $0.contains("Basis") })
    }

    func testSeparateBlocksCannotSupplyMissingPriceFields() throws {
        let page = try read("<p>EUR</p><p>19 / Monat</p><p>7 EUR</p><p>/ Jahr</p>")
        XCTAssertEqual(page.prices, ["EUR 7 / Zeitraum offen"])
    }

    func testTableCellsAndHeadingsDoNotInventPrices() throws {
        let page = try read("""
        <table><tr><th>EUR</th><td>19 / Monat</td></tr>
        <tr><td>7 EUR</td><td>/ Jahr</td></tr></table>
        <h3>USD</h3><section>99 / month</section>
        <p><strong>CHF</strong> 8 / Monat</p>
        """)
        XCTAssertEqual(page.prices, ["EUR 7 / Zeitraum offen", "CHF 8 / Monat"])
    }

    func testPricePeriodsAndAmbiguousThousands() throws {
        let page = try read("""
        <p>9,99&nbsp;&euro;/Monat</p><p>USD 85 per year</p><p>&pound;19 einmalig</p>
        <p>CHF 3.40 / month</p><p>1.200 €</p><p>2 999 EUR</p><p>GBP 1,000</p>
        """)
        XCTAssertEqual(page.prices, ["EUR 9.99 / Monat", "USD 85 / Jahr", "GBP 19 / einmalig", "CHF 3.40 / Monat"])
    }

    func testProjectAndCompoundLicense() throws {
        let project = try read("""
        {"full_name":"a/b","description":"Example","archived":true,
         "license":{"spdx_id":"Apache-2.0"},"token":"not visible"}
        """, "application/vnd.github+json", source: "https://api.github.com/repos/a/b")
        XCTAssertEqual(project.title, "a/b")
        XCTAssertEqual(project.licenses, ["Apache-2.0"])
        XCTAssertEqual(project.issues, ["Archiviertes Projekt"])
        XCTAssertFalse(project.text.contains("not visible"))
        let note = try read("/* SPDX-License-Identifier: (Apache-2.0 OR MIT) AND BSD-2-Clause */", "text/plain")
        XCTAssertEqual(note.licenses, ["(Apache-2.0 OR MIT) AND BSD-2-Clause"])
        let unknown = try read(#"{"full_name":"a/b","license":{"spdx_id":"NOASSERTION"}}"#, "application/json")
        XCTAssertTrue(unknown.licenses.isEmpty)
        XCTAssertTrue(unknown.issues.contains("Lizenzangabe offen"))
    }

    func testBoundedAndMalformedInput() throws {
        XCTAssertThrowsError(try read(String(repeating: "x", count: 262_145)))
        XCTAssertThrowsError(try read("invalid", "application/json"))
        XCTAssertThrowsError(try read("[]", "application/json"))
        XCTAssertThrowsError(try read("a\u{0}b", "text/plain"))
        XCTAssertThrowsError(try read("title", "application/octet-stream"))
        let truncated = try read(String(repeating: "a", count: 32_010), "text/markdown")
        XCTAssertEqual(truncated.text.count, 32_000)
        XCTAssertEqual(truncated.summary.count, 480)
        let page = try read("<p>Visible</p><script>hidden > <a href='/bad'>hide")
        XCTAssertEqual(page.text, "Visible")
        XCTAssertTrue(page.links.isEmpty)
    }
}
