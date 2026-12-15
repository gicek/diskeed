"""The languages Diskeed ships besides English, its source language.

localize_appcast.py and bump_version.sh require a release note per version in each of them. The string catalogs
are checked by strings.swift, which reads their languages from the catalogs.
"""
LANGUAGES = ["zh-Hans", "zh-Hant"]
