"""Write a Rust crate's licence notices from `cargo metadata`.

Usage:
  notices.py --metadata FILTERED --all-metadata ALL --crate NAME --triple TRIPLE
             --license-texts TEXTS --out DIR

FILTERED is `cargo metadata --filter-platform TRIPLE`, ALL the same without
the filter (every package in `Cargo.lock`), TEXTS a JSON object from crate
name to the files the workspace supplies for each version of that crate that
ships no licence text. It writes DIR/THIRD-PARTY-NOTICES and the crate's own
licence files into DIR, or exits 1 listing every problem at once.
"""

import argparse
import json
import os
import re
import sys

# A licence text at any depth of a third-party package.
THIRD_PARTY = re.compile(r"^(licen[cs]e|copying|copyright|notice|unlicense)", re.IGNORECASE)
# The crate's own licence, in its directory or at the workspace root.
OWN = re.compile(r"^(licen[cs]e|copying)", re.IGNORECASE)
RULE = "-" * 75
# A store path's hash, left out of a supplied file's name.
STORE_HASH = re.compile(r"^[0-9a-z]{32}-")


def version_key(version):
    """Sort `1.10.0` after `1.9.0`; a pre-release part sorts as text."""
    return [(0, int(part), "") if part.isdigit() else (1, 0, part) for part in re.split(r"[.+-]", version)]


def package_dir(package):
    return os.path.dirname(package["manifest_path"])


def third_party_texts(package):
    """The package's licence files: its `license-file`, then every file at any
    depth whose name matches, as (path relative to the package, real path)."""
    root = package_dir(package)
    found = {}
    declared = package.get("license_file")
    if declared:
        path = os.path.join(root, declared)
        if os.path.isfile(path):
            found[os.path.realpath(path)] = os.path.normpath(declared)
    for directory, subdirectories, names in os.walk(root, followlinks=True):
        subdirectories.sort()
        for name in sorted(names):
            path = os.path.join(directory, name)
            if THIRD_PARTY.match(name) and os.path.isfile(path):
                found.setdefault(os.path.realpath(path), os.path.relpath(path, root))
    return sorted(((relative, real) for real, relative in found.items()), key=lambda item: item[0])


def own_texts(package, workspace_root):
    """The crate's own licence files: its `license-file`, otherwise matching
    names in its directory, otherwise the same names at the workspace root."""
    declared = package.get("license_file")
    if declared:
        path = os.path.join(package_dir(package), declared)
        return [path] if os.path.isfile(path) else []
    for directory in (package_dir(package), workspace_root):
        names = sorted(
            name for name in os.listdir(directory) if OWN.match(name) and os.path.isfile(os.path.join(directory, name))
        )
        if names:
            return [os.path.join(directory, name) for name in names]
    return []


def read(path):
    with open(path, "rb") as file:
        return file.read()


def main():
    parser = argparse.ArgumentParser()
    for flag in ("--metadata", "--all-metadata", "--crate", "--triple", "--license-texts", "--out"):
        parser.add_argument(flag, required=True)
    args = parser.parse_args()

    with open(args.metadata) as file:
        metadata = json.load(file)
    with open(args.all_metadata) as file:
        every = json.load(file)
    with open(args.license_texts) as file:
        supplied = json.load(file)

    packages = {package["id"]: package for package in metadata["packages"]}
    nodes = {node["id"]: node for node in metadata["resolve"]["nodes"]}
    problems = []

    roots = [
        package
        for package in metadata["packages"]
        if package["name"] == args.crate and package["source"] is None and package["id"] in metadata["workspace_members"]
    ]
    if len(roots) != 1:
        sys.exit(f"forge notices: the workspace has no member named {args.crate}")
    crate = roots[0]

    # Normal and build edges from the crate; dev edges are skipped. With
    # `--filter-platform`, cargo has already dropped the edges this target
    # does not take.
    reached = set()
    pending = [crate["id"]]
    while pending:
        current = pending.pop()
        if current in reached:
            continue
        reached.add(current)
        for dependency in nodes[current]["deps"]:
            if any(kind["kind"] in (None, "build") for kind in dependency["dep_kinds"]):
                pending.append(dependency["pkg"])
    third_party = sorted(
        (packages[id] for id in reached if packages[id]["source"] is not None),
        key=lambda package: (package["name"], version_key(package["version"])),
    )

    # The workspace's table: every name must be a third-party package in
    # `Cargo.lock`, and at least one of its versions must ship no text.
    locked = {}
    for package in every["packages"]:
        if package["source"] is not None:
            locked.setdefault(package["name"], []).append(package)
    for name in sorted(supplied):
        if name not in locked:
            problems.append(
                f"`[workspace.metadata.np.license-texts]` names {name}, which no third-party package in Cargo.lock is: remove the entry"
            )
        elif all(third_party_texts(package) for package in locked[name]):
            problems.append(
                f"`[workspace.metadata.np.license-texts]` names {name}, but every version of it in Cargo.lock ships its own licence text: remove the entry"
            )

    # Each package's texts: its own, otherwise the workspace's; a package with
    # neither is listed.
    entries = []
    missing = []
    for package in third_party:
        texts = [(relative, read(real)) for relative, real in third_party_texts(package)]
        if not texts and package["name"] in supplied:
            texts = [
                (f"supplied by the workspace: {STORE_HASH.sub('', os.path.basename(path))}", read(path))
                for path in supplied[package["name"]]
            ]
        if not texts:
            missing.append(f"  {package['name']} {package['version']} ({package.get('license') or 'no license declared'})")
        entries.append((package, texts))
    if missing:
        problems.append(
            "these packages ship no licence text:\n"
            + "\n".join(missing)
            + "\nList each crate under `[workspace.metadata.np.license-texts]` in the workspace's Cargo.toml, as"
            + ' `<crate> = ["<path from the workspace root>", …]`, against its licence text copied from upstream.'
        )

    own = own_texts(crate, metadata["workspace_root"])
    if not own and (crate.get("license") or crate.get("license_file")):
        problems.append(
            f"{args.crate} declares a licence but ships no text of it: add its `license-file`, or a LICENSE, LICENCE or COPYING file in its directory or at the workspace root"
        )

    if problems:
        print(f"forge notices for {args.crate} ({args.triple}):", file=sys.stderr)
        for problem in problems:
            print(f"- {problem}", file=sys.stderr)
        sys.exit(1)

    os.makedirs(args.out, exist_ok=True)
    for path in own:
        name = os.path.basename(path)
        if name in ("THIRD-PARTY-NOTICES", "toolchain"):
            sys.exit(f"forge notices: {args.crate}'s licence file {name} has a name forge writes")
        with open(os.path.join(args.out, name), "wb") as file:
            file.write(read(path))

    # Byte-identical texts are printed once, numbered in order of first use.
    numbers = {}
    shippers = []
    texts = []
    for package, files in entries:
        for relative, text in files:
            if text not in numbers:
                numbers[text] = len(texts) + 1
                texts.append(text)
                shippers.append([])
            shippers[numbers[text] - 1].append(f"{package['name']} {package['version']}: {relative}")

    out = []
    out.append(f"Third-party notices for {args.crate}, built for {args.triple}\n\n")
    if not entries:
        out.append(f"{args.crate} is built from no third-party package.\n")
    else:
        out.append(
            f"{args.crate} is built from the third-party packages listed below. Each\n"
            "package's licence texts follow as the package ships them. A text that\n"
            "several packages ship byte for byte is printed once, under the list of\n"
            "the packages that ship it.\n"
        )
    out.append(
        "\nThe notices of the Rust standard library, and of the C runtime linked\n"
        "into the binary, are in the toolchain directory beside this file.\n"
    )
    if entries:
        out.append("\nPackages\n========\n")
        for package, files in entries:
            out.append(f"\n{package['name']} {package['version']}\n")
            out.append(f"  license: {package.get('license') or 'not declared'}\n")
            out.append(f"  repository: {package.get('repository') or 'not declared'}\n")
            out.append(
                "  texts: " + ", ".join(f"{numbers[text]} ({relative})" for relative, text in files) + "\n"
            )
        out.append("\nTexts\n=====\n")
    data = "".join(out).encode()
    for number, text in enumerate(texts, start=1):
        header = f"\n{RULE}\nText {number}, shipped by:\n" + "".join(f"  {line}\n" for line in shippers[number - 1])
        data += (header + f"{RULE}\n\n").encode() + text
        if not text.endswith(b"\n"):
            data += b"\n"
    with open(os.path.join(args.out, "THIRD-PARTY-NOTICES"), "wb") as file:
        file.write(data)


if __name__ == "__main__":
    main()
