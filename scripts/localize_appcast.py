#!/usr/bin/env python3
"""Adds localized release notes to a Sparkle appcast (run by scripts/release.sh and publish.sh).

    scripts/localize_appcast.py <appcast.xml> <version>    # add the translations to the appcast
    scripts/localize_appcast.py --missing <version>        # list languages with missing or unedited notes
    scripts/localize_appcast.py --check <appcast.xml>      # list languages the appcast has no notes for

Release notes live in docs/release-notes/<version>: en.md, and <lang>.md for each language in
scripts/languages.py. generate_appcast embeds the English notes as the item's <description>; this marks
it xml:lang="en" and adds a <description xml:lang="..."> in Markdown for each translation after it.

Sparkle shows the description whose language best matches the app's (preferredLocalizationsFromArray). A
language without notes gets the first one, so English comes first.
"""
import pathlib
import re
import sys

sys.dont_write_bytecode = True
root = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(root / "scripts"))
from languages import LANGUAGES  # noqa: E402

NOTES = root / "docs/release-notes"
# bump_version.sh starts every template with this; notes that still contain it are unedited.
TEMPLATE_MARK = "TODO:"


def notes_path(version, language):
    return NOTES / version / f"{language}.md"


def missing(version):
    """Languages whose notes are missing, empty or still the template."""
    result = []
    for language in ["en", *LANGUAGES]:
        path = notes_path(version, language)
        text = path.read_text(encoding="utf-8") if path.exists() else ""
        if not text.strip() or TEMPLATE_MARK in text:
            result.append(language)
    return result


def localize(appcast, version):
    xml = appcast.read_text(encoding="utf-8")
    english = re.search(r'<description( sparkle:format="markdown")?>', xml)
    if english is None or xml.count("<description") != 1:
        sys.exit(f"{appcast}: expected exactly one <description> from generate_appcast")
    opening = english.group(0).replace("<description", '<description xml:lang="en"', 1)
    xml = xml[: english.start()] + opening + xml[english.end():]
    end = xml.index("</description>") + len("</description>")
    indent = re.search(r"\n([ \t]*)<description", xml).group(1)
    added = []
    for language in LANGUAGES:
        path = notes_path(version, language)
        if not path.exists():
            continue
        text = path.read_text(encoding="utf-8")
        if "]]>" in text:
            sys.exit(f"{path}: contains ]]>, which can't be embedded in CDATA")
        added.append(f'\n{indent}<description xml:lang="{language}" sparkle:format="markdown"><![CDATA[{text}]]></description>')
        print(f"    release notes: {language}")
    appcast.write_text(xml[:end] + "".join(added) + xml[end:], encoding="utf-8")


def unlocalized(appcast):
    """Languages, English included, that the appcast has no release notes for."""
    xml = appcast.read_text(encoding="utf-8")
    present = set(re.findall(r'<description xml:lang="([^"]+)"', xml))
    return [language for language in ["en", *LANGUAGES] if language not in present]


if __name__ == "__main__":
    args = sys.argv[1:]
    if len(args) == 2 and args[0] == "--missing":
        print(" ".join(missing(args[1])))
    elif len(args) == 2 and args[0] == "--check":
        print(" ".join(unlocalized(pathlib.Path(args[1]))))
    elif len(args) == 2:
        localize(pathlib.Path(args[0]), args[1])
    else:
        sys.exit(__doc__)
