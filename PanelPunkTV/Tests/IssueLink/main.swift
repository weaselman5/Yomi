import Foundation
for path in ["saga/1", "/saga/1", "https://batcave.biz/saga/1"] {
    precondition(BatCaveIssueLink.resolve(path)?.absoluteString == "https://batcave.biz/saga/1")
}
for path in ["", "/", "//example.com/issue", "https://batcave.biz.example.org/1",
             "https://example.org@batcave.biz/1", "http://batcave.biz/a", "file:///tmp/x",
             "https://batcave.biz:8443/1", "javascript:alert(1)", "https://img.batcave.biz/file"] {
    precondition(BatCaveIssueLink.resolve(path) == nil)
}
print("Issue link tests passed")
let issue = URL(string: "https://batcave.biz/Saga%20One?issue=1&mode=a+b#4")!
let browser = BatCaveIssueLink.browser(issue)!
precondition(browser.scheme == "appletvbrowser" && browser.host == "open")
precondition(URLComponents(url: browser, resolvingAgainstBaseURL: false)?.queryItems ==
             [URLQueryItem(name: "url", value: issue.absoluteString)])
precondition(BatCaveIssueLink.browser(URL(string: "https://other.example.org/a")!) == nil)
print("Companion browser link tests passed")
