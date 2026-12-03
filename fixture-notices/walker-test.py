"""forge's notices walker on prepared metadata.

Usage: walker-test.py WALKER

Builds a workspace and its third-party packages under the current directory,
writes the `cargo metadata` the walker reads, and checks what it writes or
refuses: texts found at any depth and through `license-file`, byte-identical
texts printed once, dev edges skipped and build edges kept, workspace members
left out, versions in numeric order, supplied texts, every textless package
listed at once, stale and contradicted entries, and the crate's own licence.
"""

import json
import os
import subprocess
import sys

WALKER = sys.argv[1]
HERE = os.getcwd()
REGISTRY = "registry+https://github.com/rust-lang/crates.io-index"


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as file:
        file.write(text)


def package(name, version, source=REGISTRY, license="MIT", license_file=None, root=None):
    root = root or os.path.join(HERE, "registry", f"{name}-{version}")
    os.makedirs(root, exist_ok=True)
    return {
        "id": f"{name}@{version}",
        "name": name,
        "version": version,
        "source": source,
        "license": license,
        "license_file": license_file,
        "repository": f"https://example.invalid/{name}",
        "manifest_path": os.path.join(root, "Cargo.toml"),
    }


def edge(target, kind=None):
    return {"pkg": target, "dep_kinds": [{"kind": kind, "target": None}]}


# Third-party packages and their texts.
write("registry/a-1.9.0/LICENSE-MIT", "MIT text\n")
write("registry/a-1.10.0/LICENSE-MIT", "MIT text, a later year\n")
write("registry/b-2.0.0/legal.txt", "b's terms\n")
write("registry/b-2.0.0/vendor/zlib/COPYING", "zlib text\n")
write("registry/c-1.0.0/LICENSE-MIT", "MIT text\n")
write("registry/d-0.1.0/src/lib.rs", "")
write("registry/e-0.1.0/src/lib.rs", "")
write("registry/f-1.0.0/README.md", "no licence here\n")
write("supplied/e-LICENSE", "e's supplied text\n")
write("supplied/f-LICENSE", "f's supplied text\n")


def workspace(name, own=None, root_licence=None, license="MIT", license_file=None):
    """A workspace `name` whose member `app` reaches the packages above."""
    root = os.path.join(HERE, name)
    app_dir = os.path.join(root, "crate", "app")
    shared_dir = os.path.join(root, "crate", "shared")
    os.makedirs(app_dir, exist_ok=True)
    os.makedirs(shared_dir, exist_ok=True)
    if own:
        for file, text in own.items():
            write(os.path.join(app_dir, file), text)
    if root_licence:
        write(os.path.join(root, "LICENSE"), root_licence)
    app = package("app", "0.1.0", source=None, license=license, license_file=license_file, root=app_dir)
    shared = package("shared", "0.1.0", source=None, license=None, root=shared_dir)
    packages = [
        app,
        shared,
        package("a", "1.10.0"),
        package("a", "1.9.0"),
        package("b", "2.0.0", license_file="legal.txt"),
        package("c", "1.0.0"),
        package("d", "0.1.0"),
        package("e", "0.1.0"),
        package("f", "1.0.0", license="Apache-2.0"),
    ]
    nodes = [
        {
            "id": "app@0.1.0",
            "deps": [
                edge("a@1.10.0"),
                edge("a@1.9.0"),
                edge("b@2.0.0", "build"),
                edge("d@0.1.0", "dev"),
                edge("shared@0.1.0"),
            ],
        },
        {"id": "shared@0.1.0", "deps": [edge("e@0.1.0")]},
        {"id": "a@1.10.0", "deps": []},
        {"id": "a@1.9.0", "deps": [edge("c@1.0.0")]},
        {"id": "b@2.0.0", "deps": [edge("f@1.0.0")]},
        {"id": "c@1.0.0", "deps": []},
        {"id": "d@0.1.0", "deps": []},
        {"id": "e@0.1.0", "deps": []},
        {"id": "f@1.0.0", "deps": []},
    ]
    metadata = {
        "packages": packages,
        "workspace_members": ["app@0.1.0", "shared@0.1.0"],
        "resolve": {"nodes": nodes, "root": None},
        "workspace_root": root,
    }
    path = os.path.join(HERE, f"{name}.json")
    with open(path, "w") as file:
        json.dump(metadata, file)
    return path


def run(name, metadata, texts):
    texts_path = os.path.join(HERE, f"{name}-texts.json")
    with open(texts_path, "w") as file:
        json.dump({crate: [os.path.join(HERE, "supplied", f"{crate}-LICENSE")] for crate in texts}, file)
    out = os.path.join(HERE, f"{name}-out")
    result = subprocess.run(
        [sys.executable, WALKER, "--metadata", metadata, "--all-metadata", metadata, "--crate", "app",
         "--triple", "x86_64-unknown-linux-musl", "--license-texts", texts_path, "--out", out],
        capture_output=True,
        text=True,
    )
    return result, out


failures = []


def check(name, condition, detail):
    if not condition:
        failures.append(f"{name}: {detail}")


def refused(name, result, expected):
    check(name, result.returncode == 1, f"expected exit 1, got {result.returncode}: {result.stderr}")
    for text in expected:
        check(name, text in result.stderr, f"expected {text!r} in: {result.stderr}")


plain = workspace("plain", own={"LICENSE": "app's licence\n"})

# Found: every text, deduplicated, in order.
result, out = run("found", plain, ["e", "f"])
check("found", result.returncode == 0, result.stderr)
if result.returncode == 0:
    with open(os.path.join(out, "THIRD-PARTY-NOTICES")) as file:
        notices = file.read()
    with open(os.path.join(out, "LICENSE")) as file:
        check("found own", file.read() == "app's licence\n", "LICENSE is not the crate's own")
    check("found files", sorted(os.listdir(out)) == ["LICENSE", "THIRD-PARTY-NOTICES"], str(os.listdir(out)))
    check("found dedupe", notices.count("MIT text\n") == 1, "the shared MIT text is not printed once")
    check(
        "found shippers",
        "Text 1, shipped by:\n  a 1.9.0: LICENSE-MIT\n  c 1.0.0: LICENSE-MIT\n" in notices,
        "a 1.9.0 and c 1.0.0 do not share text 1",
    )
    check("found depth", "b 2.0.0: vendor/zlib/COPYING" in notices, "the nested COPYING is missing")
    check("found license-file", "b 2.0.0: legal.txt" in notices, "the license-file is missing")
    check("found supplied", "e 0.1.0: supplied by the workspace: e-LICENSE" in notices, "e's supplied text is missing")
    check("found order", notices.index("\na 1.9.0\n") < notices.index("\na 1.10.0\n"), "1.9.0 does not sort before 1.10.0")
    check("found dev", "\nd 0.1.0\n" not in notices, "the dev dependency is listed")
    check("found member", "\nshared 0.1.0\n" not in notices and "\napp 0.1.0\n" not in notices, "a workspace member is listed")
    check("found header", "  license: Apache-2.0\n  repository: https://example.invalid/f\n" in notices, "f's header")

# Missing: every textless package at once, with the remedy.
result, _ = run("missing", plain, [])
refused("missing", result, ["e 0.1.0 (MIT)", "f 1.0.0 (Apache-2.0)", "[workspace.metadata.np.license-texts]"])

# Stale and contradicted entries, reported together.
result, _ = run("stale", plain, ["e", "f", "zzz", "c"])
refused("stale", result, ["names zzz, which no third-party package", "names c, but every version"])

# The crate's own licence: `license-file`, then the workspace root, and a
# declared licence with no text refused.
declared = workspace("declared", own={"TERMS": "app's terms\n", "LICENSE": "unused\n"}, license_file="TERMS")
result, out = run("own-file", declared, ["e", "f"])
check("own-file", result.returncode == 0 and os.listdir(out).count("TERMS") == 1 and "LICENSE" not in os.listdir(out), result.stderr)
fallback = workspace("fallback", root_licence="the workspace's licence\n")
result, out = run("own-root", fallback, ["e", "f"])
check("own-root", result.returncode == 0 and os.path.isfile(os.path.join(out, "LICENSE")), result.stderr)
textless = workspace("textless")
result, _ = run("own-missing", textless, ["e", "f"])
refused("own-missing", result, ["app declares a licence but ships no text"])
undeclared = workspace("undeclared", license=None)
result, out = run("own-none", undeclared, ["e", "f"])
check("own-none", result.returncode == 0 and os.listdir(out) == ["THIRD-PARTY-NOTICES"], result.stderr)

if failures:
    print("\n".join(failures), file=sys.stderr)
    sys.exit(1)
