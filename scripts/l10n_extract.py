#!/usr/bin/env python3
"""
Extract user-facing localization keys from the BatSign Swift sources and
compare them against Feather/Resources/Localizable.xcstrings.

Command-line builds never run Xcode's string extraction, so keys that only
exist in code silently stay English. This script approximates what Xcode
extracts:

  * `.localized("…")`, `String.localized("…")`, `LocalizedStringKey.localized("…")`
  * `NSLocalizedString("…", …)`, `String(localized: "…")`
  * `LocalizedStringResource = "…"`, `IntentDescription("…")`
  * the first (unlabelled) string-literal argument of SwiftUI views and
    modifiers that take a LocalizedStringKey (Text, Button, Label, Section,
    Toggle, Picker, NavigationLink, TextField, Menu, .navigationTitle, .alert,
    .confirmationDialog, …), including both branches of a ternary.

Interpolations are mapped to the format specifiers Xcode uses (%@, %lld, %lf;
positional %1$@ … when there is more than one argument). The type of an
interpolated expression is guessed from its spelling (see `_spec`); keys with
interpolations are flagged so they can be reviewed.

Skipped: Text(verbatim:), Logger/print/os_log messages, systemImage:/image
names, identifiers, URLs, and any literal that is not in one of the contexts
above.

Usage:
  scripts/l10n_extract.py            # list keys missing from the catalog
  scripts/l10n_extract.py --all      # list every extracted key with locations
  scripts/l10n_extract.py --json     # machine-readable {key: [locations]}
  scripts/l10n_extract.py --lang zh-Hans   # keys lacking that localization
"""
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DIRS = ("Feather", "Shared", "BatSignLiveActivity")
CATALOG = os.path.join(ROOT, "Feather/Resources/Localizable.xcstrings")

# Callees whose first unlabelled literal argument is a LocalizedStringKey.
SWIFTUI_KEY_CALLEES = {
    "Text", "Button", "Label", "Section", "Toggle", "Picker", "NavigationLink",
    "TextField", "SecureField", "Menu", "Link", "LabeledContent", "Stepper",
    "ProgressView", "DisclosureGroup", "ContentUnavailableView", "Tab",
    "navigationTitle", "alert", "confirmationDialog", "help",
    "accessibilityLabel", "accessibilityHint", "badge", "ShareLink",
}
# Calls whose first literal is a key no matter the label.
LOCALIZE_CALLEES = {"localized", "NSLocalizedString", "IntentDescription"}
# Labelled arguments that are LocalizedStringKeys (e.g. .searchable(prompt:)).
KEY_LABELS = {("searchable", "prompt"), ("String", "localized"),
              # Components that look their String title up at runtime
              # (`Text(.localized(title))`).
              ("BSRowLabel", "title")}


def swift_files():
    for d in DIRS:
        for root, _, files in os.walk(os.path.join(ROOT, d)):
            for f in sorted(files):
                if f.endswith(".swift"):
                    yield os.path.join(root, f)


def lex(src):
    """Return (literals, masked). literals: [(start, end, body, kind)].
    masked: src with comments and literal bodies blanked (same length)."""
    out = []
    masked = list(src)
    i, n = 0, len(src)

    def blank(a, b):
        for k in range(a, b):
            if masked[k] != "\n":
                masked[k] = " "

    while i < n:
        if src.startswith("//", i):
            j = src.find("\n", i)
            j = n if j < 0 else j
            blank(i, j)
            i = j
            continue
        if src.startswith("/*", i):
            depth, a = 0, i
            while i < n:
                if src.startswith("/*", i):
                    depth += 1
                    i += 2
                elif src.startswith("*/", i):
                    depth -= 1
                    i += 2
                else:
                    i += 1
                if depth == 0:
                    break
            blank(a, i)
            continue
        if src.startswith('#"', i):
            j = src.find('"#', i + 2)
            out.append((i, j + 2, src[i + 2:j], "raw"))
            blank(i + 2, j)
            i = j + 2
            continue
        if src.startswith('"""', i):
            j = src.find('"""', i + 3)
            out.append((i, j + 3, src[i + 3:j], "multi"))
            blank(i + 3, j)
            i = j + 3
            continue
        if src[i] == '"':
            j = i + 1
            while j < n:
                c = src[j]
                if c == "\\" and j + 1 < n and src[j + 1] == "(":
                    depth, k = 0, j + 1
                    while k < n:
                        if src[k] == "(":
                            depth += 1
                        elif src[k] == ")":
                            depth -= 1
                            if depth == 0:
                                break
                        elif src[k] == '"':
                            k += 1
                            while k < n and src[k] != '"':
                                if src[k] == "\\":
                                    k += 1
                                k += 1
                        k += 1
                    j = k + 1
                    continue
                if c == "\\":
                    j += 2
                    continue
                if c == '"' or c == "\n":
                    break
                j += 1
            out.append((i, j + 1, src[i + 1:j], "str"))
            blank(i + 1, j)
            i = j + 1
            continue
        i += 1
    return out, "".join(masked)


def enclosing_call(masked, pos):
    """Find the innermost unclosed '(' before pos. Returns
    (callee, label, is_first_arg) for the argument the literal sits in."""
    depth = 0
    k = pos - 1
    commas = 0
    while k >= 0:
        c = masked[k]
        if c in ")]}":
            depth += 1
        elif c in "([{":
            if depth == 0:
                if c != "(":
                    return None, None, False
                break
            depth -= 1
        elif c == "," and depth == 0:
            commas += 1
        k -= 1
    if k < 0:
        return None, None, False
    m = re.search(r"([A-Za-z_][\w]*)\s*$", masked[:k])
    callee = m.group(1) if m else None
    # Label of the current argument: text since the last top-level comma/paren.
    seg_start = k + 1
    depth = 0
    for q in range(pos - 1, k, -1):
        c = masked[q]
        if c in ")]}":
            depth += 1
        elif c in "([{":
            depth -= 1
        elif c == "," and depth == 0:
            seg_start = q + 1
            break
    seg = masked[seg_start:pos]
    lm = re.match(r"\s*([A-Za-z_]\w*)\s*:(?!:)", seg)
    label = lm.group(1) if lm and "?" not in seg[: lm.end()] else None
    return callee, label, commas == 0


# Interpolations whose type the spelling heuristic gets wrong, keyed by
# (path relative to the repo, expression). Checked by hand.
OVERRIDES = {
    ("Feather/Backend/Observable/DownloadManager.swift", "status"): "%lld",
    ("Feather/Backend/Observable/DownloadManager.swift", "total"): "%@",
    ("Feather/Backend/Observable/DownloadRescue.swift", "status"): "%lld",
}

_INT_HINT = re.compile(
    r"(count|Count|total|index|Index|position|seconds|minutes|hours|days|number|"
    r"\bInt\(|\bn\b|\bi\b|queued|started|signed|failed|restored|retired|"
    r"dropped|settled|step|percent|limit|size|days)")
_DBL_HINT = re.compile(r"(Double\(|progress|fraction|ratio)")


def _spec(expr, overrides):
    e = expr.strip()
    if e in overrides:
        return overrides[e]
    if re.search(r"\.(formatted|description|localizedDescription|name|title|path|"
                 r"lastPathComponent|absoluteString|uppercased|lowercased)\b", e) \
            or "??" in e and '"' in e or "formattedByteCount" in e or e.endswith("Text"):
        return "%@"
    if _DBL_HINT.search(e) and "Int(" not in e:
        return "%lf"
    if _INT_HINT.search(e):
        return "%lld"
    return "%@"


def to_key(body, overrides=None):
    """Convert a Swift literal body into the catalog key Xcode would emit.
    Returns (key, [interpolated exprs])."""
    overrides = overrides or {}
    parts, exprs = [], []
    i, n = 0, len(body)
    while i < n:
        c = body[i]
        if c == "\\" and i + 1 < n:
            nx = body[i + 1]
            if nx == "(":
                depth, k = 0, i + 1
                while k < n:
                    if body[k] == "(":
                        depth += 1
                    elif body[k] == ")":
                        depth -= 1
                        if depth == 0:
                            break
                    elif body[k] == '"':
                        k += 1
                        while k < n and body[k] != '"':
                            if body[k] == "\\":
                                k += 1
                            k += 1
                    k += 1
                exprs.append(body[i + 2:k])
                parts.append(None)
                i = k + 1
                continue
            parts.append({"n": "\n", "t": "\t", '"': '"', "\\": "\\", "'": "'",
                          "0": "\0"}.get(nx, nx))
            i += 2
            continue
        if c == "%":
            parts.append("%%" if exprs or "\\(" in body else "%")
            i += 1
            continue
        parts.append(c)
        i += 1
    specs = [_spec(e, overrides) for e in exprs]
    out, idx = [], 0
    for p in parts:
        if p is None:
            s = specs[idx]
            out.append(s if len(specs) == 1 else "%%%d$%s" % (idx + 1, s[1:]))
            idx += 1
        else:
            out.append(p)
    return "".join(out), exprs


def _looks_like_text(key):
    if not re.search(r"[A-Za-z]", key):
        return False
    if re.fullmatch(r"[\w.\-/:]+", key) and ("." in key or "/" in key) and " " not in key:
        return False  # identifiers, symbols, paths
    return True


def extract(overrides=None):
    keys = {}
    for path in swift_files():
        src = open(path, encoding="utf-8").read()
        lits, masked = lex(src)
        for a, b, body, kind in lits:
            if kind != "str":
                continue
            callee, label, first = enclosing_call(masked, a)
            if callee is None:
                continue
            ok = False
            # The literal must be the whole argument (or a ternary branch):
            # `Text(name ?? "App")` or `"a" + b` is a plain String, not a key.
            before = masked[:a].rstrip()
            after = masked[b:].lstrip()
            whole = (before.endswith(("(", ",", "?", ":")) and not before.endswith("??")
                     and after[:1] in (",", ")", ":") )
            if not whole:
                continue
            if callee in LOCALIZE_CALLEES and first:
                ok = True
            elif (callee, label) in KEY_LABELS:
                ok = True
            elif callee in SWIFTUI_KEY_CALLEES and first and label is None:
                ok = True
            elif callee == "Text" and label is None:
                ok = True
            if not ok:
                continue
            # LocalizedStringResource = "…"
            rel = os.path.relpath(path, ROOT)
            ov = dict(overrides or {})
            ov.update({e: v for (f, e), v in OVERRIDES.items() if f == rel})
            key, exprs = to_key(body, ov)
            if not _looks_like_text(key):
                continue
            ln = src.count("\n", 0, a) + 1
            keys.setdefault(key, []).append(
                "%s:%d%s" % (os.path.relpath(path, ROOT), ln, " [interp]" if exprs else ""))
        for m in re.finditer(r'LocalizedStringResource\s*=\s*"([^"\\]*)"', masked):
            body = src[m.start(1):m.end(1)]
            keys.setdefault(body, []).append(
                "%s:%d" % (os.path.relpath(path, ROOT), src.count("\n", 0, m.start()) + 1))
    return keys


def main(argv):
    keys = extract()
    catalog = json.load(open(CATALOG, encoding="utf-8"))["strings"]
    if "--json" in argv:
        print(json.dumps(keys, ensure_ascii=False, indent=2, sort_keys=True))
        return
    if "--all" in argv:
        for k in sorted(keys, key=str.lower):
            print("%-60s %s" % (json.dumps(k, ensure_ascii=False), ", ".join(keys[k])))
        return
    lang = argv[argv.index("--lang") + 1] if "--lang" in argv else None
    missing = []
    for k in sorted(keys, key=str.lower):
        entry = catalog.get(k)
        if entry is None:
            missing.append((k, "missing"))
        elif lang and lang not in entry.get("localizations", {}) and k != "":
            missing.append((k, "no " + lang))
    for k, why in missing:
        print("%-10s %-60s %s" % (why, json.dumps(k, ensure_ascii=False), ", ".join(keys[k])))
    print("# %d extracted keys, %d need work" % (len(keys), len(missing)), file=sys.stderr)


if __name__ == "__main__":
    main(sys.argv[1:])
