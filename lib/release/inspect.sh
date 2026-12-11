# Judge a release target's install prefix before it is packed, every file in
# it, and refuse it naming each file that would not run without Nix.
#
#   inspect <target> <prefix> <piece> <kind>
#   inspect linux-x86_64 <prefix> <piece> desktop <glibc> <needed>
#   inspect windows-x86_64 <prefix> <piece> desktop <needed>
#
# target  linux-x86_64, windows-x86_64, darwin-aarch64, darwin-x86_64 or web
# prefix  the directory to pack (a link to it is followed)
# piece   the piece's name: the prefix must hold bin/<piece> (bin/<piece>.exe
#         on Windows)
# kind    the piece's kind: cli, backend, web, library, flake, unknown or
#         desktop. Every kind but desktop is judged by the rules below.
# glibc   a Linux desktop app's glibc floor, as 2.35 (`passthru.native.glibc`)
# needed  the shared libraries a Linux desktop app's binary may name, or the
#         DLLs a Windows one may import, separated by spaces
#         (`passthru.native.needed`)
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
# A desktop app is released for darwin-aarch64, as a sealed bundle in place
# of bin/<piece>, for linux-x86_64 and windows-x86_64, as install prefixes
# around a binary built outside Nix, and, a Bevy app, for web, its site.
#
# On darwin-aarch64 the prefix holds exactly one entry, <Title>.app, a
# directory, whose:
#   Contents/Info.plist  holds every key forge writes: CFBundleExecutable
#           (the piece), CFBundleIdentifier (letters, digits and - in two or
#           more parts joined by .), CFBundleName and CFBundleDisplayName
#           (the title: 1 to 15 characters, none of / \ : * ? " < > | and no
#           control character), CFBundleShortVersionString and
#           CFBundleVersion (equal), CFBundlePackageType APPL,
#           CFBundleIconFile AppIcon, CFBundleInfoDictionaryVersion 6.0,
#           LSMinimumSystemVersion and NSHighResolutionCapable true;
#   Contents/MacOS/      holds CFBundleExecutable alone;
#   Mach-O files         lie in Contents/MacOS/, flat in Contents/Helpers/
#           or under Contents/Frameworks/ (codesign does not police where
#           code lies); each holds arm64, links only macOS's libraries
#           (/usr/lib/, /System/Library/) or the bundle's own (@rpath/,
#           @executable_path/, @loader_path/), has no LC_RPATH into
#           /nix/store, and needs no macOS newer than LSMinimumSystemVersion;
# and the bundle passes `codesign --verify --deep --strict`, which checks
# every nested code's signature with the bundle's seal. Other files are
# judged as above.
#
# On linux-x86_64 the prefix holds bin/<piece>, its launcher entry
# share/applications/<piece>.desktop and its icon
# share/icons/hicolor/512x512/apps/<piece>.png. bin/<piece> is dynamic,
# linked against the build runner's glibc: an x86-64 position-independent
# executable whose interpreter is /lib64/ld-linux-x86-64.so.2, with no
# RUNPATH or RPATH, no /nix/store anywhere in it, no GLIBC_ symbol version
# above <glibc>, and every NEEDED library in <needed>. Every other file,
# ELF files included, is judged as above.
#
# On windows-x86_64 the prefix holds bin/<piece>.exe, a PE32+ x86-64 program
# with the Windows GUI subsystem (a desktop app opens no console window)
# importing only DLLs in <needed> (compared without case), and no other PE
# file. Every other file is judged as above.
#
# On web the prefix is a site: index.html, <piece>.js and <piece>_bg.wasm,
# which begins with the WebAssembly magic, \0asm. It holds no ELF, Mach-O or
# PE file, and no file names /nix/store anywhere in it, the wasm included.
# Only a desktop app (a Bevy app) has this target.
#
# Exits 0 when the prefix passes, 1 listing every problem when it does not,
# and 2 on bad arguments.

usage() {
  echo "usage: ${0##*/} <target> <prefix> <piece> <kind>" >&2
  echo "       ${0##*/} linux-x86_64 <prefix> <piece> desktop <glibc> <needed>" >&2
  echo "       ${0##*/} windows-x86_64 <prefix> <piece> desktop <needed>" >&2
  exit 2
}

lower() {
  tr '[:upper:]' '[:lower:]' <<< "$1"
}

# A Linux desktop app's glibc floor and allowed NEEDED libraries, or a
# Windows one's allowed DLLs (lower case), the list as
# " <library> <library> … ".
floor=""
allowed=()
if [ $# -eq 6 ] && [ "$1" = linux-x86_64 ] && [ "$4" = desktop ]; then
  floor=$5
  read -r -a allowed <<< "$6"
elif [ $# -eq 5 ] && [ "$1" = windows-x86_64 ] && [ "$4" = desktop ]; then
  read -r -a allowed <<< "$(lower "$5")"
elif [ $# -ne 4 ] || { [ "$4" = desktop ] && { [ "$1" = linux-x86_64 ] || [ "$1" = windows-x86_64 ]; }; }; then
  usage
fi
needed=" ${allowed[*]} "
target=$1
prefix=$2
piece=$3
kind=$4

refuse() {
  echo "$piece: $*" >&2
  exit 2
}

case "$target" in
  linux-x86_64 | windows-x86_64 | darwin-aarch64 | darwin-x86_64 | web) ;;
  *) refuse "$target is not a release target forge knows" ;;
esac
case "$piece" in
  "" | */* | . | ..) refuse "'$piece' is not a piece name" ;;
esac
case "$kind" in
  cli | backend | web | library | flake | unknown)
    [ "$target" != web ] || refuse "web is a desktop app's target (a Bevy app's site), not a $kind's"
    ;;
  desktop)
    case "$target" in
      darwin-aarch64 | linux-x86_64 | windows-x86_64 | web) ;;
      *) refuse "forge releases a desktop app for darwin-aarch64, linux-x86_64, windows-x86_64 and web only, not $target" ;;
    esac
    ;;
  *) refuse "'$kind' is not a kind forge knows" ;;
esac
if [ "$kind" = desktop ] && [ "$target" = linux-x86_64 ]; then
  [[ $floor =~ ^[0-9]+\.[0-9]+$ ]] || refuse "'$floor' is not a glibc version such as 2.35"
  [ ${#allowed[@]} -gt 0 ] || refuse "the list of libraries the binary may need is empty"
fi
if [ "$kind" = desktop ] && [ "$target" = windows-x86_64 ]; then
  [ ${#allowed[@]} -gt 0 ] || refuse "the list of DLLs the .exe may import is empty"
fi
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

# A desktop app's bundle, as `bundle` finds it: its path in the prefix, and
# the LSMinimumSystemVersion its Mach-O files are held to. Each stays empty
# when the bundle or the value cannot be read.
app=""
minimum=""

# The keys forge writes in a bundle's Info.plist, each with its type.
plist_keys="CFBundleExecutable:string CFBundleIdentifier:string CFBundleName:string CFBundleDisplayName:string CFBundleShortVersionString:string CFBundleVersion:string CFBundlePackageType:string CFBundleIconFile:string CFBundleInfoDictionaryVersion:string LSMinimumSystemVersion:string NSHighResolutionCapable:bool"

# A desktop app's layout: the prefix's one entry, `<Title>.app`; its
# Info.plist; `Contents/MacOS/` holding the executable alone; and the seal,
# which `codesign --verify --deep --strict` checks with every nested code's
# signature. Where code lies is judged file by file, in `macho`.
bundle() {
  local entries=() apps=() entry listed plist key type want value title characters
  local name="" identifier="" display="" short="" version=""
  while IFS= read -r -d '' entry; do
    entries+=("${entry#./}")
  done < <(find . -mindepth 1 -maxdepth 1 -print0 | LC_ALL=C sort -z)
  for entry in "${entries[@]}"; do
    if [[ $entry == *.app ]] && [ -d "$entry" ] && [ ! -L "$entry" ]; then
      apps+=("$entry")
    fi
  done
  if [ ${#entries[@]} -ne 1 ] || [ ${#apps[@]} -ne 1 ]; then
    listed=nothing
    if [ ${#entries[@]} -gt 0 ]; then
      listed=$(printf '%s\n' "${entries[@]}" | awk '{ printf "%s%s", (NR > 1 ? ", " : ""), $0 }')
    fi
    problem "." "holds $listed; a desktop app's prefix holds one entry, its <Title>.app bundle"
  fi
  if [ ${#apps[@]} -ne 1 ]; then
    return 0
  fi
  app=${apps[0]}

  if ! command -v plutil > /dev/null || ! command -v codesign > /dev/null; then
    problem "$app" "is a bundle, which only macOS can inspect (plutil and codesign)"
    return 0
  fi

  title=${app%.app}
  # Characters, not bytes: UTF-8 continuation bytes are not counted.
  characters=$(printf '%s' "$title" | LC_ALL=C tr -d '\200-\277' | wc -c)
  characters=$((characters))
  if [ "$characters" -lt 1 ] || [ "$characters" -gt 15 ]; then
    problem "$app" "has a title of $characters characters; a title is 1 to 15 characters"
  fi
  case "$title" in
    *[\\:*?\"\<\>\|]*) problem "$app" "has a title holding one of \\ : * ? \" < > |" ;;
  esac
  if printf '%s' "$title" | LC_ALL=C grep -q '[[:cntrl:]]'; then
    problem "$app" "has a title holding a control character"
  fi

  plist=$app/Contents/Info.plist
  if [ -L "$plist" ] || [ ! -f "$plist" ]; then
    problem "$plist" "is missing; the bundle must hold its Info.plist"
  elif ! plutil -lint -s -- "$plist" > /dev/null 2>&1; then
    problem "$plist" "is not a property list plutil can read"
  else
    for entry in $plist_keys; do
      key=${entry%%:*}
      want=${entry#*:}
      if ! type=$(plutil -type "$key" -- "$plist" 2> /dev/null); then
        problem "$plist" "has no $key"
        continue
      fi
      if [ "$type" != "$want" ]; then
        problem "$plist" "has $key as a $type, not a $want"
        continue
      fi
      value=$(plutil -extract "$key" raw -o - -- "$plist")
      case "$key" in
        CFBundleExecutable)
          [ "$value" = "$piece" ] || problem "$plist" "has CFBundleExecutable \"$value\", not the piece's name, $piece"
          ;;
        CFBundleIdentifier) identifier=$value ;;
        CFBundleName) name=$value ;;
        CFBundleDisplayName) display=$value ;;
        CFBundleShortVersionString) short=$value ;;
        CFBundleVersion) version=$value ;;
        CFBundlePackageType)
          [ "$value" = APPL ] || problem "$plist" "has CFBundlePackageType \"$value\", not APPL"
          ;;
        CFBundleIconFile)
          [ "$value" = AppIcon ] || problem "$plist" "has CFBundleIconFile \"$value\", not AppIcon"
          ;;
        CFBundleInfoDictionaryVersion)
          [ "$value" = 6.0 ] || problem "$plist" "has CFBundleInfoDictionaryVersion \"$value\", not 6.0"
          ;;
        LSMinimumSystemVersion)
          if [[ $value =~ ^[0-9]+(\.[0-9]+){1,2}$ ]]; then
            minimum=$value
          else
            problem "$plist" "has LSMinimumSystemVersion \"$value\", not a macOS version such as 14.0"
          fi
          ;;
        NSHighResolutionCapable)
          [ "$value" = true ] || problem "$plist" "has NSHighResolutionCapable false, not true"
          ;;
      esac
    done
    if [ -n "$identifier" ] && ! [[ $identifier =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]]; then
      problem "$plist" "has CFBundleIdentifier \"$identifier\", not a reverse-DNS name (letters, digits and - in two or more parts joined by .)"
    fi
    if [ -n "$name" ] && [ "$name" != "$title" ]; then
      problem "$plist" "has CFBundleName \"$name\", not the bundle's title, $title"
    fi
    if [ -n "$display" ] && [ "$display" != "$title" ]; then
      problem "$plist" "has CFBundleDisplayName \"$display\", not the bundle's title, $title"
    fi
    if [ -n "$short" ] && [ -n "$version" ] && [ "$short" != "$version" ]; then
      problem "$plist" "has CFBundleShortVersionString $short and CFBundleVersion $version, not one version"
    fi
  fi

  if [ -L "$app/Contents/Resources/AppIcon.icns" ] || [ ! -f "$app/Contents/Resources/AppIcon.icns" ]; then
    problem "$app/Contents/Resources/AppIcon.icns" "is missing; CFBundleIconFile names it"
  fi
  if [ -L "$app/Contents/MacOS/$piece" ] || [ ! -f "$app/Contents/MacOS/$piece" ]; then
    problem "$app/Contents/MacOS/$piece" "is missing; the bundle must hold the app's executable"
  fi
  if [ -d "$app/Contents/MacOS" ]; then
    while IFS= read -r -d '' entry; do
      [ "${entry##*/}" = "$piece" ] && continue
      problem "$entry" "is in Contents/MacOS/, which holds the app's executable alone; a helper tool goes flat in Contents/Helpers/"
    done < <(find "$app/Contents/MacOS" -mindepth 1 -maxdepth 1 -print0 | LC_ALL=C sort -z)
  fi

  local seal
  if ! seal=$(codesign --verify --deep --strict -- "$app" 2>&1); then
    problem "$app" "is not validly sealed (codesign --verify --deep --strict): $(awk '{ $1 = $1; print }' <<< "$seal" | paste -s -d ' ' -)"
  fi
}

# A Bevy app's site: its page, the glue and the wasm, which must be one.
site() {
  local path magic
  for path in index.html "$piece.js" "${piece}_bg.wasm"; do
    if [ -L "$path" ] || [ ! -f "$path" ]; then
      problem "$path" "is missing; a web build's site holds its page, its glue and its wasm"
    fi
  done
  path=${piece}_bg.wasm
  if [ ! -L "$path" ] && [ -f "$path" ]; then
    magic=$(head -c 4 -- "$path" | od -An -tx1 | tr -d ' \n')
    if [ "$magic" != 0061736d ]; then
      problem "$path" "does not begin with the WebAssembly magic (\\0asm)"
    fi
  fi
}

# The layout.
if [ "$kind" = desktop ] && [ "$target" = darwin-aarch64 ]; then
  bundle
elif [ "$target" = web ]; then
  site
else
  binary=bin/$piece
  [ "$target" = windows-x86_64 ] && binary=bin/$piece.exe
  if [ -L "$binary" ] || [ ! -f "$binary" ]; then
    problem "$binary" "is missing; the prefix must hold the piece's binary"
  fi
  if [ "$kind" = desktop ] && [ "$target" = linux-x86_64 ]; then
    for path in "share/applications/$piece.desktop" "share/icons/hicolor/512x512/apps/$piece.png"; do
      if [ -L "$path" ] || [ ! -f "$path" ]; then
        problem "$path" "is missing; a desktop app's prefix holds its launcher entry and its icon"
      fi
    done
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
  if [ "$kind" = desktop ] && [ "$path" = "bin/$piece" ]; then
    linked "$path"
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

# A Linux desktop app's own binary, built on the release runner against its
# glibc and the window libraries: dynamic, but loading nothing from Nix and
# nothing newer than the floor.
linked() {
  local path=$1 header programs dynamic versions interpreter="" line library libraries highest stored count
  if ! header=$(readelf -hW -- "$path" 2>&1) \
    || ! programs=$(readelf -lW -- "$path" 2>&1) \
    || ! dynamic=$(readelf -dW -- "$path" 2>&1) \
    || ! versions=$(readelf -VW -- "$path" 2>&1); then
    problem "$path" "readelf cannot read it"
    return
  fi
  if ! grep -q 'Machine:.*X86-64' <<< "$header"; then
    problem "$path" "is not an x86-64 ELF file ($(grep 'Machine:' <<< "$header" | awk '{ $1 = ""; print substr($0, 2) }'))"
  fi
  line=$(grep 'program interpreter' <<< "$programs" || true)
  if [ -n "$line" ]; then
    interpreter=$(awk '{ print $NF }' <<< "$line" | tr -d ']')
  fi
  # A position-independent executable is ELF type DYN with an interpreter.
  if ! grep -q 'Type:[[:space:]]*DYN' <<< "$header"; then
    problem "$path" "is not a position-independent executable ($(grep 'Type:' <<< "$header" | awk '{ $1 = ""; print substr($0, 2) }'))"
  fi
  if [ -z "$interpreter" ]; then
    problem "$path" "has no program interpreter; a desktop app's binary is dynamic, loaded by /lib64/ld-linux-x86-64.so.2"
  elif [ "$interpreter" != /lib64/ld-linux-x86-64.so.2 ]; then
    problem "$path" "has the program interpreter $interpreter, not /lib64/ld-linux-x86-64.so.2"
  fi
  while IFS= read -r line; do
    problem "$path" "has a run path ($(awk '{ print $2 }' <<< "$line" | tr -d '()') $(awk -F'[][]' '{ print $2 }' <<< "$line")); its libraries come from the system's own"
  done < <(grep -E '\((RUNPATH|RPATH)\)' <<< "$dynamic" || true)
  libraries=$(awk -F'[][]' '/\(NEEDED\)/ { print $2 }' <<< "$dynamic")
  echo "$path needs: $(paste -s -d ' ' - <<< "$libraries")"
  while IFS= read -r library; do
    [ -n "$library" ] || continue
    case "$needed" in
      *" $library "*) ;;
      *) problem "$path" "needs $library, which is not one of the libraries it may need:${needed% }" ;;
    esac
  done <<< "$libraries"
  # The newest glibc symbol version it asks for, from the version needs.
  highest=$(awk '/^Version needs section/ { needs = 1; next } /^Version (definition|symbols) section/ { needs = 0 } needs { for (i = 1; i <= NF; i++) if ($i ~ /^GLIBC_[0-9]+(\.[0-9]+)+$/) print substr($i, 7) }' <<< "$versions" | sort -V | tail -n 1)
  if [ -n "$highest" ] && [ "$(printf '%s\n%s\n' "$floor" "$highest" | sort -V | tail -n 1)" != "$floor" ]; then
    problem "$path" "needs GLIBC_$highest, newer than the glibc floor $floor"
  fi
  # Anywhere in the file: a panic location or an embedded path into the
  # store fails on every machine without it. The interpreter, named above,
  # aside.
  stored=$(strings -a -- "$path" | grep -F /nix/store | grep -vxF -- "${interpreter:-/}" || true)
  if [ -n "$stored" ]; then
    count=$(wc -l <<< "$stored")
    problem "$path" "names /nix/store in $((count)) string(s), the first: $(head -n 1 <<< "$stored")"
  fi
}

macho() {
  local path=$1 arch archs links rpaths signature minos
  case "$target" in
    darwin-aarch64) arch=arm64 ;;
    darwin-x86_64) arch=x86_64 ;;
    *)
      problem "$path" "is a Mach-O file; only the darwin archives may hold one"
      return
      ;;
  esac
  if [ "$kind" = desktop ]; then
    # codesign does not police where code lies: Apple's places for it are
    # the executable's folder (which `bundle` holds to the executable
    # alone), Helpers/ (flat) and Frameworks/.
    case "$path" in
      "$app"/Contents/MacOS/* | "$app"/Contents/Frameworks/*) ;;
      "$app"/Contents/Helpers/*/*) problem "$path" "is Mach-O code in a folder in Contents/Helpers/, which is flat" ;;
      "$app"/Contents/Helpers/*) ;;
      *) problem "$path" "is Mach-O code outside Contents/MacOS/, Contents/Helpers/ and Contents/Frameworks/" ;;
    esac
  fi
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
  if [ "$kind" = desktop ]; then
    # A bundle's code links macOS's libraries and its own, nothing else.
    while IFS= read -r line; do
      problem "$path" "links a library outside macOS and the bundle: $line"
    done < <(grep -v ':$' <<< "$links" | awk '{ print $1 }' \
      | grep -vE '^(/usr/lib/|/System/Library/|@rpath/|@executable_path/|@loader_path/)' || true)
  else
    while IFS= read -r line; do
      problem "$path" "links a library from /nix/store: $(awk '{ print $1 }' <<< "$line")"
    done < <(grep -v ':$' <<< "$links" | grep /nix/store || true)
  fi
  rpaths=$(otool -l "$path" | awk '$1 == "cmd" { rpath = ($2 == "LC_RPATH") } rpath && $1 == "path" { print $2 }')
  while IFS= read -r line; do
    problem "$path" "has an LC_RPATH into /nix/store: $line"
  done < <(grep /nix/store <<< "$rpaths" || true)
  if [ "$kind" = desktop ]; then
    # The oldest macOS it runs on, which LSMinimumSystemVersion promises.
    # Its signature is checked with the bundle's seal (`bundle`): `codesign
    # -v` on the app's executable would judge the whole bundle again.
    minos=$(otool -l "$path" | awk '
      $1 == "cmd" { build = ($2 == "LC_BUILD_VERSION"); legacy = ($2 == "LC_VERSION_MIN_MACOSX") }
      build && $1 == "minos" { print $2 }
      legacy && $1 == "version" { print $2 }
    ' | sort -V | tail -n 1)
    if [ -n "$minimum" ] && [ -n "$minos" ] \
      && [ "$(printf '%s\n%s\n' "$minimum" "$minos" | sort -V | tail -n 1)" != "$minimum" ]; then
      problem "$path" "needs macOS $minos, newer than LSMinimumSystemVersion $minimum"
    fi
  elif ! signature=$(codesign -v -- "$path" 2>&1); then
    problem "$path" "is not validly signed: $(awk '{ $1 = $1; print }' <<< "$signature" | paste -s -d ' ' -)"
  fi
}

pe() {
  local path=$1 description=$2 imports dll dlls subsystem
  if [ "$target" != windows-x86_64 ]; then
    problem "$path" "is a PE file; only the windows-x86_64 archive may hold one"
    return
  fi
  if [ "$kind" = desktop ] && [ "$path" != "bin/$piece.exe" ]; then
    problem "$path" "is a PE file; a desktop app's archive holds bin/$piece.exe and no other"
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
  dlls=$(awk '/DLL Name:/ { print $3 }' <<< "$imports")
  # A desktop app's .exe: a GUI program importing only what Windows ships.
  if [ "$kind" = desktop ]; then
    subsystem=$(awk '$1 == "Subsystem" { $1 = ""; $2 = ""; print substr($0, 3) }' <<< "$imports")
    if [ "$subsystem" != "(Windows GUI)" ]; then
      problem "$path" "has the subsystem ${subsystem:-none}, not (Windows GUI); a desktop app opens no console window"
    fi
    echo "$path imports: $(paste -s -d ' ' - <<< "$dlls")"
    while IFS= read -r dll; do
      [ -n "$dll" ] || continue
      case "$needed" in
        *" $(lower "$dll") "*) ;;
        *) problem "$path" "imports $dll, which is not one of the DLLs it may import:${needed% }" ;;
      esac
    done <<< "$dlls"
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
  done <<< "$dlls"
}

other() {
  local path=$1 first lines count
  # A site's files are served to a browser: none names the store, the
  # wasm's panic locations included.
  if [ "$target" = web ]; then
    count=$(LC_ALL=C grep -caF /nix/store -- "$path" || true)
    if [ "$count" -gt 0 ]; then
      problem "$path" "names /nix/store ($count line(s)); a site's files name no store path"
    fi
    return
  fi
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
