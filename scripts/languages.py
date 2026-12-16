"""The languages Diskeed ships besides English, its source language.

localize_appcast.py and bump_version.sh require a release note per version in each of them, and strings.swift a
translation of every text. project.yml names the same languages, with English, as CFBundleLocalizations, which
strings.swift checks.
"""
LANGUAGES = ["zh-Hans", "zh-Hant"]
