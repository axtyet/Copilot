"""Check theme boundaries without building the app. Run from any directory."""
from pathlib import Path
import re
import sys

APP = Path(__file__).resolve().parents[1] / "mtsk"
UI = APP / "Presentation"
errors = []


def forbid(path, pattern):
    for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        if not line.lstrip().startswith("//") and re.search(pattern, line):
            errors.append(f"{path.relative_to(APP)}:{number} unexpected theme dependency: {line.strip()}")


# Requests and persisted reader choices must not inspect the current application skin.
skin = r"\b(?:AppTheme|AppSkin\w*|\w+AppearanceKind)\b"
for layer in ("Application", "Domain", "Core"):
    for file in (APP / layer).rglob("*.swift"):
        forbid(file, skin)
forbid(UI / "Reader/ReaderAppearanceLibrary.swift", skin)
forbid(UI / "DesignSystem/AppSkin.swift", r'reader\.theme\.|ReaderPreferencesStore|ReaderAppearanceLibrary')
for file in (UI / "DesignSystem").glob("*Theme.swift"):
    forbid(file, r"\b(?:\w+ViewModel|DependencyContainer|URLSession|ReaderPreferencesStore)\b")
forbid(UI / "DesignSystem/ThemePresentationPreferences.swift",
       r"\b(?:\w+ViewModel|DependencyContainer|URLSession|ReaderPreferencesStore)\b")

# Each shared action has one definition. Layouts can place the component anywhere.
for name, ids in {
    "Root/BookshelfHomePane": [
        "bookshelf.selection.start",
        "bookshelf.display.toggle",
        "bookshelf.continue",
        "bookshelf.sort",
    ],
    "Detail/BookDetailView": [
        "detail.startReading.button",
        "detail.addToBookshelf.button",
        "detail.removeFromBookshelf.button",
    ],
    "Discover/DiscoverView": [
        "discover.source.settings",
        "discover.source.controls",
    ],
    "Shared/CatalogPageView": [
        "catalog.reverse.button",
        "catalog.sourceSwitch.button",
        "catalog.scroll.toggle.button",
    ],
}.items():
    source = (UI / (name + ".swift")).read_text(encoding="utf-8")
    for identifier in ids:
        count = source.count(f'"{identifier}"')
        if count != 1:
            errors.append(f"{name}: expected one shared {identifier}, found {count}")

# Settings entries must remain reachable even when themes hide optional first-screen controls.
for name, ids in {
    "Me/MeTabView": [
        "settings.discover.displayMode",
        "settings.bookshelf.resumeCardMode",
    ],
}.items():
    source = (UI / (name + ".swift")).read_text(encoding="utf-8")
    for identifier in ids:
        if source.count(f'"{identifier}"') < 1:
            errors.append(f"{name}: expected reachable {identifier}")

# Pure theme action/header layout files must only render presentation labels and containers.
layout_forbidden = (
    r"\b(?:Button|NavigationLink|Menu|Picker|onTapGesture|onLongPressGesture|"
    r"contextMenu|accessibilityIdentifier|AnyView|\w+ViewModel|"
    r"DependencyContainer|URLSession|AppStorage|UserDefaults|ReaderPreferencesStore)\b"
)
layout_files = sorted(
    set(UI.rglob("*ActionLayouts.swift")) | set(UI.rglob("*HeaderLayouts.swift"))
)
if not layout_files:
    errors.append("Expected extracted *ActionLayouts.swift / *HeaderLayouts.swift files, found none")
for file in layout_files:
    forbid(file, layout_forbidden)

if errors:
    sys.exit("\n".join(errors))
print("Theme boundary checks passed")
