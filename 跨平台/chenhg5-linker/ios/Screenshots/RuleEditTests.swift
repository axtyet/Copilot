import XCTest
@testable import Linker

/// What the rule form can edit, what it offers, and where a rule may go.
final class RuleEditTests: XCTestCase {
    private func rule(_ line: String, _ type: String, _ value: String?, _ policy: String, noResolve: Bool? = nil, source: String? = nil, error: String? = nil) -> RuleInfo {
        RuleInfo(type: type, value: value, policy: policy, line: line, source: source, error: error, noResolve: noResolve)
    }

    private var rules: [RuleInfo] {
        [rule("SRC-IP-CIDR,192.168.1.5/32,DIRECT", "SRC-IP-CIDR", "192.168.1.5/32", "DIRECT", source: "device"),
         rule("SRC-IP-CIDR,192.168.1.6/32,DIRECT", "SRC-IP-CIDR", "192.168.1.6/32", "DIRECT", source: "device"),
         rule("DOMAIN,a.com,Proxy", "DOMAIN", "a.com", "Proxy"),
         rule("DOMAIN,b.com,Proxy", "DOMAIN", "b.com", "Proxy"),
         rule("DOMAIN,c.com,Proxy", "DOMAIN", "c.com", "Proxy"),
         rule("MATCH,Proxy", "MATCH", nil, "Proxy", source: "final")]
    }

    func testTheFormWritesTheRuleBack() {
        for r in [rule("DOMAIN-SUFFIX,google.com,Proxy", "DOMAIN-SUFFIX", "google.com", "Proxy"),
                  rule("IP-CIDR,10.0.0.0/8,DIRECT,no-resolve", "IP-CIDR", "10.0.0.0/8", "DIRECT", noResolve: true),
                  rule("MATCH,Proxy", "MATCH", nil, "Proxy")] {
            XCTAssertEqual(RuleEdit.form(r)?.line, r.line)
        }
        XCTAssertEqual(RuleEdit.form(rule("DOMAIN, a.com, My Group", "DOMAIN", "a.com", "My Group"))?.line, "DOMAIN,a.com,My Group")
    }

    func testWhatTheFormCannotWriteStaysText() {
        XCTAssertNil(RuleEdit.form(rule("BOGUS,x", "BOGUS", nil, "", error: "unknown rule type")))
        XCTAssertNil(RuleEdit.form(rule("DOMAIN,a.com,Proxy,something-new", "DOMAIN", "a.com", "Proxy")))
    }

    func testComplete() {
        XCTAssertFalse(RuleForm(value: "a.com").complete)
        XCTAssertFalse(RuleForm(value: " ", policy: "Proxy").complete)
        XCTAssertTrue(RuleForm(value: "a.com", policy: "Proxy").complete)
        XCTAssertTrue(RuleForm(type: "MATCH", policy: "Proxy").complete)
    }

    func testTypesOffered() {
        var all = RuleTypes(types: ["DOMAIN", "DOMAIN-SUFFIX", "RULE-SET", "PROCESS-NAME"].map { RuleTypeInfo(type: $0, kind: "") }, policies: [], ruleSets: [])
        XCTAssertEqual(RuleEdit.types(all, current: nil).map(\.type), ["DOMAIN-SUFFIX", "DOMAIN"])
        XCTAssertEqual(RuleEdit.types(all, current: "PROCESS-NAME").map(\.type), ["DOMAIN-SUFFIX", "DOMAIN", "PROCESS-NAME"])
        all.ruleSets = ["ads"]
        XCTAssertEqual(RuleEdit.types(all, current: nil).map(\.type), ["DOMAIN-SUFFIX", "DOMAIN", "RULE-SET"])
    }

    func testRange() {
        XCTAssertEqual(RuleEdit.range(rules, 1), 0...1)
        XCTAssertEqual(RuleEdit.range(rules, 3), 2...4)
        XCTAssertEqual(RuleEdit.range(rules, 5), 5...5)
    }

    /// Linker counts rules from 0, the list from 1.
    func testAChangeNamesThePlaceTheListShows() {
        XCTAssertEqual(Words.places("rule.moved", ["rule": "MATCH,3", "to": "3"]), ["rule": "MATCH,3", "to": "4"])
        XCTAssertEqual(Words.places("rule.added", ["pos": "0"]), ["pos": "1"])
        XCTAssertEqual(Words.places("override.moved", ["to": "1"]), ["to": "1"])
        XCTAssertEqual(Words.places("group.renamed", ["to": "7"]), ["to": "7"])
    }

    func testDragging() {
        let all = rules
        let plain: [Int?] = [0, 1, 2, 3, 4, 5]
        // Down past two rules, up by one, and dropped where it was.
        XCTAssertEqual(RuleEdit.target(rows: plain, from: 2, drop: 5, in: all), 4)
        XCTAssertEqual(RuleEdit.target(rows: plain, from: 3, drop: 2, in: all), 2)
        XCTAssertNil(RuleEdit.target(rows: plain, from: 3, drop: 3, in: all))
        XCTAssertNil(RuleEdit.target(rows: plain, from: 3, drop: 4, in: all))
        // Never above the device rules or below the final one.
        XCTAssertEqual(RuleEdit.target(rows: plain, from: 4, drop: 0, in: all), 2)
        XCTAssertEqual(RuleEdit.target(rows: plain, from: 2, drop: 6, in: all), 4)
        XCTAssertEqual(RuleEdit.target(rows: plain, from: 0, drop: 5, in: all), 1)
        XCTAssertNil(RuleEdit.target(rows: plain, from: 5, drop: 0, in: all))
        // Dropped just above the final rule or below it, also under a rule an
        // override adds at the end: just above the final rule.
        XCTAssertEqual(RuleEdit.target(rows: plain, from: 3, drop: 5, in: all), 4)
        XCTAssertEqual(RuleEdit.target(rows: plain, from: 3, drop: 6, in: all), 4)
        XCTAssertEqual(RuleEdit.target(rows: plain + [nil], from: 3, drop: 7, in: all), 4)
        // The final rule and an override's go back wherever they are dropped.
        XCTAssertNil(RuleEdit.target(rows: plain, from: 5, drop: 3, in: all))
        XCTAssertNil(RuleEdit.target(rows: plain + [nil], from: 6, drop: 0, in: all))
        // A rule an override adds, in between, does not count.
        let mixed: [Int?] = [0, 1, 2, nil, 3, 4, 5]
        XCTAssertEqual(RuleEdit.target(rows: mixed, from: 2, drop: 5, in: all), 3)
        XCTAssertNil(RuleEdit.target(rows: mixed, from: 2, drop: 4, in: all))
        XCTAssertNil(RuleEdit.target(rows: mixed, from: 3, drop: 0, in: all))
    }
}
