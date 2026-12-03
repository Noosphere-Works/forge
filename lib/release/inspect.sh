# Judge a release target's install prefix before it is packed, every file in
# it, and refuse it naming each file that would not run without Nix.
#
#   inspect <target> <prefix> <piece> <kind>
#
# target  linux-x86_64, windows-x86_64, darwin-aarch64 or darwin-x86_64
# prefix  the directory to pack (a link to it is followed)
# piece   the piece's name: the prefix must hold bin/<piece> (bin/<piece>.exe
#         on Windows)
# kind    cli, backend, web, library, flake or unknown: a CLI's prefix must
#         also hold a non-empty share/licenses/<piece>/THIRD-PARTY-NOTICES
#
# By `file`'s reading, each regular file is:
#   ELF     linux-x86_64 only: x86-64, no program interpreter, and no
#           /nix/store in its program headers or dynamic section.
#   Mach-O  darwin targets only: holds the target's architecture, links no
#           /nix/store library, has no LC_RPATH into /nix/store, and passes
#           `codesign -v`.
#   PE      windows-x86_64 only: PE32+ x86-64, and imports no mingw runtime
#           DLL unless that DLL ships beside it.
#   other   no #! line naming /nix/store, and, when not executable, no
#           /nix/store in its text. An executable is not searched beyond its
#           #! line: a Rust binary embeds the paths of its vendored sources.
# The prefix holds regular files and directories only.
#
# Exits 0 when the prefix passes, 1 listing every problem when it does not,
# and 2 on bad arguments.

if [ $# -ne 4 ]; then
  echo "usage: ${0##*/} <target> <prefix> <piece> <kind>" >&2
  exit 2
fi
target=$1
prefix=$2
piece=$3
kind=$4

refuse() {
  echo "$piece: $*" >&2
  exit 2
}

case "$target" in
  linux-x86_64 | windows-x86_64 | darwin-aarch64 | darwin-x86_64) ;;
  *) refuse "$target is not a release target forge knows" ;;
esac
case "$kind" in
  cli | backend | web | library | flake | unknown) ;;
  *) refuse "$kind is not a piece kind" ;;
esac
case "$piece" in
  "" | */* | . | ..) refuse "'$piece' is not a piece name" ;;
esac
[ -d "$prefix" ] || refuse "$prefix is not a directory"

# Every path below is relative to the prefix, so no tool's output names the
# store path the prefix itself may live at.
cd "$prefix"

problems=()
problem() {
  problems+=("$1: $2")
}

# The mingw runtime DLLs a Nix-built Windows binary can import, which no
# Windows machine has unless the archive ships them.
mingw_runtime=" libwinpthread-1.dll libgcc_s_seh-1.dll libgcc_s_dw2-1.dll libstdc++-6.dll libssp-0.dll libatomic-1.dll libgomp-1.dll libquadmath-0.dll "

lower() {
  tr '[:upper:]' '[:lower:]' <<< "$1"
}

# The layout.
binary=bin/$piece
[ "$target" = windows-x86_64 ] && binary=bin/$piece.exe
if [ -L "$binary" ] || [ ! -f "$binary" ]; then
  problem "$binary" "is missing; the prefix must hold the piece's binary"
fi
if [ "$kind" = cli ]; then
  notices=share/licenses/$piece/THIRD-PARTY-NOTICES
  if [ -L "$notices" ] || [ ! -s "$notices" ]; then
    problem "$notices" "is missing or empty; a CLI's prefix must hold its licence notices"
  fi
fi
while IFS= read -r -d '' path; do
  problem "${path#./}" "is a symlink; the archive holds regular files and directories only"
done < <(find . -type l -print0 | LC_ALL=C sort -z)
while IFS= read -r -d '' path; do
  problem "${path#./}" "is not a regular file or directory"
done < <(find . ! -type f ! -type d ! -type l -print0 | LC_ALL=C sort -z)

elf() {
  local path=$1 header programs dynamic interpreter stored
  if [ "$target" != linux-x86_64 ]; then
    problem "$path" "is an ELF file; only the linux-x86_64 archive may hold one"
    return
  fi
  if ! header=$(readelf -hW -- "$path" 2>&1) \
    || ! programs=$(readelf -lW -- "$path" 2>&1) \
    || ! dynamic=$(readelf -dW -- "$path" 2>&1); then
    problem "$path" "readelf cannot read it"
    return
  fi
  if ! grep -q 'Machine:.*X86-64' <<< "$header"; then
    problem "$path" "is not an x86-64 ELF file ($(grep 'Machine:' <<< "$header" | awk '{ $1 = ""; print substr($0, 2) }'))"
  fi
  interpreter=$(grep 'program interpreter' <<< "$programs" || true)
  if [ -n "$interpreter" ]; then
    problem "$path" "has a program interpreter ($(awk '{ print $NF }' <<< "$interpreter" | tr -d ']')); a Linux executable must be static"
  fi
  # The interpreter, named above, aside.
  stored=$(grep -v 'program interpreter' <<< "$programs"$'\n'"$dynamic" | grep /nix/store || true)
  if [ -n "$stored" ]; then
    while IFS= read -r line; do
      problem "$path" "refers to /nix/store: $(awk '{ $1 = $1; print }' <<< "$line")"
    done <<< "$stored"
  fi
}

macho() {
  local path=$1 arch archs links rpaths signature
  case "$target" in
    darwin-aarch64) arch=arm64 ;;
    darwin-x86_64) arch=x86_64 ;;
    *)
      problem "$path" "is a Mach-O file; only the darwin archives may hold one"
      return
      ;;
  esac
  if ! command -v otool > /dev/null || ! command -v lipo > /dev/null || ! command -v codesign > /dev/null; then
    problem "$path" "is a Mach-O file, which only macOS can inspect (otool, lipo and codesign)"
    return
  fi
  if ! archs=$(lipo -archs "$path" 2>&1); then
    problem "$path" "lipo cannot read it: $archs"
    return
  fi
  case " $archs " in
    *" $arch "*) ;;
    *) problem "$path" "does not hold $arch (it holds: $archs)" ;;
  esac
  # otool's header lines name the file and end in ':'.
  if ! links=$(otool -L "$path" 2>&1); then
    problem "$path" "otool cannot read it: $links"
    return
  fi
  while IFS= read -r line; do
    problem "$path" "links a library from /nix/store: $(awk '{ print $1 }' <<< "$line")"
  done < <(grep -v ':$' <<< "$links" | grep /nix/store || true)
  rpaths=$(otool -l "$path" | awk '$1 == "cmd" { rpath = ($2 == "LC_RPATH") } rpath && $1 == "path" { print $2 }')
  while IFS= read -r line; do
    problem "$path" "has an LC_RPATH into /nix/store: $line"
  done < <(grep /nix/store <<< "$rpaths" || true)
  if ! signature=$(codesign -v -- "$path" 2>&1); then
    problem "$path" "is not validly signed: $(awk '{ $1 = $1; print }' <<< "$signature" | paste -s -d ' ' -)"
  fi
}

pe() {
  local path=$1 description=$2 imports dll
  if [ "$target" != windows-x86_64 ]; then
    problem "$path" "is a PE file; only the windows-x86_64 archive may hold one"
    return
  fi
  case "$description" in
    PE32+*x86-64*) ;;
    *)
      problem "$path" "is not a PE32+ x86-64 file ($description)"
      return
      ;;
  esac
  if ! imports=$(objdump -p -- "$path" 2>&1); then
    problem "$path" "objdump cannot read it"
    return
  fi
  while IFS= read -r dll; do
    [ -n "$dll" ] || continue
    case "$mingw_runtime" in
      *" $(lower "$dll") "*)
        # Windows finds a DLL beside the file that imports it.
        if [ -z "$(find "$(dirname "$path")" -maxdepth 1 -type f -iname "$dll")" ]; then
          problem "$path" "imports $dll, a mingw runtime DLL the archive does not ship beside it"
        fi
        ;;
    esac
  done < <(awk '/DLL Name:/ { print $3 }' <<< "$imports")
}

other() {
  local path=$1 first lines
  first=$(head -c 2 -- "$path" | tr -d '\0')
  if [ "$first" = '#!' ]; then
    first=$(head -n 1 -- "$path")
    if grep -q /nix/store <<< "$first"; then
      problem "$path" "has a #! line into /nix/store: $first"
    fi
  elif [ ! -x "$path" ] && [ "$(file -b --mime-encoding -- "$path")" != binary ]; then
    lines=$(grep -n /nix/store -- "$path" | cut -d: -f1 | head -n 5 | tr '\n' ' ' || true)
    if [ -n "$lines" ]; then
      problem "$path" "names /nix/store (line ${lines% })"
    fi
  fi
}

count=0
while IFS= read -r -d '' path; do
  path=${path#./}
  count=$((count + 1))
  description=$(file -b -- "$path")
  case "$description" in
    ELF*) elf "$path" ;;
    Mach-O*) macho "$path" ;;
    PE32*) pe "$path" "$description" ;;
    *) other "$path" ;;
  esac
done < <(find . -type f -print0 | LC_ALL=C sort -z)

if [ ${#problems[@]} -gt 0 ]; then
  echo "$piece: the $target prefix cannot be released:" >&2
  printf '  %s\n' "${problems[@]}" >&2
  exit 1
fi
echo "$piece: the $target prefix passed ($count files)"
