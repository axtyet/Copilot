//
//  JSTweakDocsView.swift
//  lara
//
//  Documentation screens ported from Cyanide's JSTweakDocsViewController (AGPL-3.0).
//

import SwiftUI

enum JSTweakDocsMode {
    case tweak
    case repo
}

struct JSTweakDocsView: View {
    let mode: JSTweakDocsMode
    @State private var copied = false

    private var title: String {
        mode == .repo ? "Set Up a Repo" : "Build a JS Tweak"
    }

    private var markdown: String {
        mode == .repo ? repoMarkdown : tweakMarkdown
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if mode == .tweak {
                    DocCard(title: "Build JavaScript Tweaks",
                            body: "Write .js scripts that run inside SpringBoard through lara's RemoteCall bridge. Publish them as a source repo or load them locally with QuickLoader.",
                            note: "JavaScript engine contributed by @MinePlayer16")
                    DocCard(title: "Writing a Tweak",
                            body: "A tweak is a plain .js file that runs inside JavaScriptCore. 64-bit pointers are passed as hex strings (e.g. \"0x105f2a000\"). Wrap your code in an IIFE:\n\n(() => {\n  log(\"Hello from my tweak!\");\n  var app = r_msg2(\n    r_class(\"UIApplication\"),\n    \"sharedApplication\");\n  var win = r_msg2(app, \"keyWindow\");\n  // …\n})();\n\nUse log() to print to lara's log. Use r_msg2_main() instead of r_msg2() for anything that touches UIKit views.")
                    DocCard(title: "Parameter Declaration",
                            body: "Add @param comments at the top of your script. QuickLoader parses them and generates native UI controls.\n\nSyntax:\n// @param: type | varName | Label | default | range\n\nTypes:\nswitch — Boolean toggle\n// @param: switch | enabled | Enable Tweak | true\ntext — String text field\n// @param: text | label | Custom Text | Hello\ncolor — Hex color field\n// @param: color | tint | Tint Color | #00FFCC\nslider — Numeric slider with range\n// @param: slider | radius | Blur | 5.0 | 0.0-10.0\n\nDefault values auto-populate on first load.")
                    DocCard(title: "RemoteCall API",
                            body: "These functions are injected into every JS context:\n\nlog(message)\n  Print to lara's log console.\n\nr_class(name) → pointer\n  Get an Objective-C class pointer.\n  r_class(\"UIApplication\")\n\nr_sel(name) → pointer\n  Convert a string to a native SEL.\n\nr_nsstr(string) → pointer\n  Allocate an NSString in SpringBoard.\n  Call r_msg2(ptr, \"release\") when done.\n\nr_msg2(target, selector, a1, a2, a3, a4)\n  Send an ObjC message. Up to 4 args.\n\nr_msg2_main(target, selector, a1, a2, a3, a4)\n  Same but forced onto the main thread.\n  Required for all UIKit/view changes.\n\nr_responds(target, selector) → bool\n  Check if an object responds to a selector.")
                    DocCard(title: "Reading Parameters (QuickLoader)",
                            body: "QuickLoader scripts can read their @param values at runtime:\n\nr_pref_num(\"blurRadius\")   → float\nr_pref_bool(\"enableBlur\")  → boolean\nr_pref_str(\"tintColor\")    → string\n\nRepoTweaks scripts receive their parameters as pre-injected global variables instead.")
                    DocCard(title: "Timers",
                            body: "Standard timer functions are mapped to GCD queues so they never block the UI:\n\nsetInterval(fn, ms) → id\nclearInterval(id)\nsetTimeout(fn, ms) → id\nclearTimeout(id)\n\nAll active timers are cancelled when the tweak is stopped.")
                    DocCard(title: "Color Allocation Example",
                            body: "64-bit IPC can't pass CGFloat arrays directly. Allocate colors through CIColor:\n\nvar hex = \"#00FFCC\".replace('#','');\nvar r = parseInt(hex.substring(0,2),16)/255;\nvar g = parseInt(hex.substring(2,4),16)/255;\nvar b = parseInt(hex.substring(4,6),16)/255;\nvar str = r_nsstr(r+\" \"+g+\" \"+b+\" 1.0\");\nvar ci = r_msg2(\n  r_class(\"CIColor\"),\n  \"colorWithString:\", str);\nvar ui = r_msg2(\n  r_class(\"UIColor\"),\n  \"colorWithCIColor:\", ci);\nvar view = r_msg2_main(r_class(\"UIWindow\"), \"new\");\nr_msg2_main(view, \"setBackgroundColor:\", ui);\nr_msg2(str, \"release\");")
                    DocCard(title: "Tips",
                            body: "• Always use r_msg2_main for view manipulation — r_msg2 on a background thread can crash SpringBoard.\n• Release r_nsstr allocations to avoid leaking memory in the SpringBoard process.\n• Use r_responds to check selectors before calling them — iOS versions differ.\n• Test locally with QuickLoader before publishing to a repo.\n• Only run and publish scripts you trust. JS tweaks have full RemoteCall access.")
                } else {
                    DocCard(title: "Set Up a Tweak Repository",
                            body: "Host your JavaScript tweaks as an HTTPS JSON feed that lara users can add in the Sources screen. No server-side code needed — a GitHub Pages repo or any static file host works.",
                            note: nil)
                    DocCard(title: "Repository JSON Format",
                            body: "Create a JSON file with this structure:\n\n{\n  \"repoName\": \"My Repo\",\n  \"author\": \"yourname\",\n  \"tweaks\": [\n    {\n      \"id\": \"my.tweak.id\",\n      \"name\": \"My Tweak\",\n      \"description\": \"What it does\",\n      \"version\": \"1.0.0\",\n      \"symbol\": \"sparkle\",\n      \"author\": \"tweakauthor\",\n      \"scriptURL\": \"https://…/tweak.js\"\n    }\n  ]\n}\n\nHost it at any HTTPS URL. Users paste this URL into the Sources screen.")
                    DocCard(title: "Required Fields",
                            body: "repoName\n  Display name shown in the Sources list.\n\nauthor\n  Your name or handle.\n\ntweaks[].id\n  Unique identifier (e.g. \"myname.tweakname\").\n  Must be unique across your repo.\n\ntweaks[].name\n  Display name in the package list.\n\ntweaks[].description\n  Short description shown under the name.\n\ntweaks[].version\n  Version string. lara compares this to\n  detect updates for installed tweaks.\n\ntweaks[].scriptURL\n  HTTPS URL to the .js file. lara\n  downloads and caches it on refresh.")
                    DocCard(title: "Optional Fields",
                            body: "tweaks[].symbol\n  SF Symbol name for the tweak icon\n  (e.g. \"paintpalette.fill\", \"wind\").\n  Defaults to a generic package icon.\n\ntweaks[].author\n  Per-tweak author. Overrides the repo-level\n  author for this tweak.\n\ntweaks[].minIOS / maxIOS\n  Informational compatibility bounds shown\n  in the tweak detail screen.\n\ntweaks[].compatibilityNote\n  Custom compatibility text.")
                    DocCard(title: "Hosting with GitHub Pages",
                            body: "1. Create a public GitHub repo\n2. Add your .js tweak files\n3. Add a JSON file (e.g. tweaks.json)\n   pointing scriptURLs to the raw files:\n\n   \"scriptURL\":\n   \"https://yourname.github.io/repo/tweak.js\"\n\n4. Enable GitHub Pages in repo Settings\n   (Source: main branch, root folder)\n5. Share the JSON URL with users:\n   https://yourname.github.io/repo/tweaks.json")
                    DocCard(title: "Updating Tweaks",
                            body: "To push an update:\n\n1. Update the .js file at the same URL\n2. Bump the version string in the JSON\n3. Commit and push\n\nlara shows an update badge when the repo version is newer or the script changed. Users tap the tweak to reinstall the latest version.")
                    DocCard(title: "Multiple Tweaks",
                            body: "Add more entries to the tweaks array:\n\n\"tweaks\": [\n  { \"id\": \"me.hidedock\", … },\n  { \"id\": \"me.colordock\", … },\n  { \"id\": \"me.searchpill\", … }\n]\n\nEach tweak needs its own unique id and scriptURL. They all share the repo's author and repoName.")
                    DocCard(title: "Tips",
                            body: "• Use descriptive ids like \"yourname.tweakname\" to avoid collisions with other repos.\n• Keep descriptions short — they show as one or two lines in the package list.\n• Bump the version on every change so users get the update badge.\n• Test scripts locally with QuickLoader before adding them to your repo.\n• HTTPS is required — lara rejects HTTP URLs.")
                }
            }
            .padding(16)
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    UIPasteboard.general.string = markdown
                    copied = true
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                ShareLink(item: markdown) {
                    Image(systemName: "square.and.arrow.up")
                }
            }
        }
        .alert("Copied", isPresented: $copied) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Documentation copied to clipboard.")
        }
    }

    private var tweakMarkdown: String {
        """
        # lara JavaScript Tweak Documentation

        JavaScript engine contributed by @MinePlayer16.

        ## Writing a Tweak

        A tweak is a plain .js file that runs inside JavaScriptCore. 64-bit pointers are hex strings. Wrap code in an IIFE:

        ```javascript
        (() => {
          log("Hello from my tweak!");
          var app = r_msg2(r_class("UIApplication"), "sharedApplication");
          var win = r_msg2(app, "keyWindow");
        })();
        ```

        ## Parameter Declaration

        ```
        // @param: type | varName | Label | default | range
        ```

        | Type | Example |
        |------|---------|
        | `switch` | `// @param: switch \\| enabled \\| Enable \\| true` |
        | `text` | `// @param: text \\| label \\| Text \\| Hello` |
        | `color` | `// @param: color \\| tint \\| Color \\| #00FFCC` |
        | `slider` | `// @param: slider \\| radius \\| Blur \\| 5.0 \\| 0.0-10.0` |

        ## RemoteCall API

        | Function | Description |
        |----------|-------------|
        | `log(msg)` | Print to log |
        | `r_class(name)` | ObjC class pointer |
        | `r_sel(name)` | String → SEL |
        | `r_nsstr(str)` | Allocate NSString (release when done) |
        | `r_msg2(t,s,a1..a4)` | Send ObjC message |
        | `r_msg2_main(t,s,a1..a4)` | Send on main thread |
        | `r_responds(t,s)` | respondsToSelector check |

        ## QuickLoader Prefs

        ```javascript
        r_pref_num("key")  // float
        r_pref_bool("key") // bool
        r_pref_str("key")  // string
        ```

        ## Timers

        ```javascript
        setInterval(fn, ms) / clearInterval(id)
        setTimeout(fn, ms) / clearTimeout(id)
        ```
        """
    }

    private var repoMarkdown: String {
        """
        # lara Repo Setup Guide

        ## JSON Format

        ```json
        {
          "repoName": "My Repo",
          "author": "yourname",
          "tweaks": [
            {
              "id": "my.tweak.id",
              "name": "My Tweak",
              "description": "What it does",
              "version": "1.0.0",
              "symbol": "sparkle",
              "author": "tweakauthor",
              "scriptURL": "https://…/tweak.js"
            }
          ]
        }
        ```

        ## Required Fields

        - `repoName` — display name
        - `author` — your name
        - `tweaks[].id` — unique identifier
        - `tweaks[].name` — display name
        - `tweaks[].description` — short description
        - `tweaks[].version` — version for update detection
        - `tweaks[].scriptURL` — HTTPS URL to .js file

        ## Optional Fields

        - `tweaks[].symbol` — SF Symbol name for the tweak icon
        - `tweaks[].author` — per-tweak author
        - `tweaks[].minIOS` / `maxIOS` — informational compatibility bounds
        - `tweaks[].compatibilityNote` — custom compatibility text

        ## GitHub Pages Hosting

        1. Create a public repo
        2. Add .js files and a JSON index
        3. Enable GitHub Pages (Settings → Pages → main branch)
        4. Share: `https://yourname.github.io/repo/tweaks.json`

        ## Updating

        1. Update the .js file
        2. Bump the version in JSON
        3. Push — lara shows the update badge
        """
    }
}

private struct DocCard: View {
    let title: String
    let text: String
    var note: String? = nil

    init(title: String, body: String, note: String? = nil) {
        self.title = title
        self.text = body
        self.note = note
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
            Text(text)
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundColor(.secondary)
                .textSelection(.enabled)
            if let note, !note.isEmpty {
                Text(note)
                    .font(.caption.weight(.medium))
                    .foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
