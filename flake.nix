{
  description = "forge: np's project recipes for Nix";

  # `lib` builds with the `pkgs` its caller passes. It uses forge's own crane,
  # fenix and bunix, so a project declares none of them; nixpkgs here serves
  # the checks and the formatter. fenix keeps its own nixpkgs, so its
  # toolchain paths are the ones nix-community.cachix.org serves prebuilt.
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-parts = {
      url = "github:hercules-ci/flake-parts";
      inputs.nixpkgs-lib.follows = "nixpkgs";
    };
    crane.url = "github:ipetkov/crane";
    fenix.url = "github:nix-community/fenix";
    bunix = {
      url = "github:noosphere-works/bunix";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-parts.follows = "flake-parts";
    };
  };

  outputs =
    inputs@{ flake-parts, nixpkgs, ... }:
    let
      lib = import ./lib { inherit inputs; };
      piece = (builtins.fromTOML (builtins.readFile ./piece/forge/piece.toml)).package;
    in
    flake-parts.lib.mkFlake { inherit inputs; } {
      systems = [
        "aarch64-darwin"
        "aarch64-linux"
        "x86_64-linux"
      ];

      flake.lib = lib;

      perSystem =
        { pkgs, system, ... }:
        let
          inherit (lib)
            rust
            typescript
            postgres
            tools
            image
            ;

          # An assertion that names what it expected when it fails.
          expect =
            name: actual: expected:
            actual == expected
            || throw "forge check ${name}: expected ${builtins.toJSON expected}, got ${builtins.toJSON actual}";

          # An eval-only check: it holds when its assertions do, and builds
          # nothing else.
          evaluated = name: pkgs.runCommand name { } "touch $out";

          drvPaths = attrs: builtins.all (drv: builtins.isString drv.drvPath) (builtins.attrValues attrs);

          # `fixture/`, a Cargo workspace (`crate/tool`, a CLI that generates
          # every kind; `crate/declared`, a CLI that declares its release
          # targets and kinds it answers badly; `crate/shared`, a library)
          # and a bun workspace (`package/api`, a backend; `package/shared`, a
          # library).
          root = ./fixture;

          workspace = rust.workspace { inherit pkgs system root; };
          tool = rust.cli {
            inherit workspace;
            crate = "tool";
          };
          linuxAndApple = rust.cli {
            inherit workspace;
            crate = "tool";
            targets = [
              "linux-x86_64"
              "darwin-aarch64"
            ];
          };
          linuxAndAppleTargets =
            {
              aarch64-darwin = [ "darwin-aarch64" ];
              aarch64-linux = [ ];
              x86_64-linux = [ "linux-x86_64" ];
            }
            .${system};
          # `crate/declared` declares `linux-x86_64` and `darwin-aarch64` in
          # its `[package.metadata.np] targets`; a `targets` argument wins.
          declared = rust.cli {
            inherit workspace;
            crate = "declared";
          };
          declaredOverridden = rust.cli {
            inherit workspace;
            crate = "declared";
            targets = [
              "darwin-x86_64"
              "windows-x86_64"
            ];
          };
          declaredOverriddenTargets =
            {
              aarch64-darwin = [ "darwin-x86_64" ];
              aarch64-linux = [ ];
              x86_64-linux = [ "windows-x86_64" ];
            }
            .${system};
          # `fixture/invalid/crate/<crate>`: a declaration `rust.cli` refuses.
          refused =
            crate:
            builtins.tryEval (
              builtins.attrNames
                (rust.cli {
                  workspace = workspace // {
                    root = root + "/invalid";
                  };
                  inherit crate;
                }).release.targets
            );
          # The same, for `package`.
          refusedPackage =
            crate:
            builtins.tryEval
              (rust.cli {
                workspace = workspace // {
                  root = root + "/invalid";
                };
                inherit crate;
              }).package.drvPath;
          unknownTarget = builtins.tryEval (
            builtins.attrNames
              (rust.cli {
                inherit workspace;
                crate = "tool";
                targets = [ "riscv" ];
              }).release.targets
          );
          # `tool` with declared files. `helper` is an executable file;
          # `data` a directory holding a link, which the prefix holds as a
          # regular file.
          helper = pkgs.runCommand "helper" { } ''
            mkdir -p $out/bin
            printf 'helper\n' > $out/bin/helper
            chmod +x $out/bin/helper
          '';
          data = pkgs.runCommand "data" { } ''
            mkdir -p $out
            printf 'data\n' > $out/data.txt
            ln -s data.txt $out/link.txt
          '';
          declaredFile = source: {
            inherit source;
            notices = [ ];
          };
          # The helper's notice, its text without a final newline.
          helperNotice = builtins.toFile "helper-LICENSE" "the helper's licence";
          # The same entries for every target forge knows.
          everyTarget =
            entries:
            pkgs.lib.genAttrs [
              "darwin-aarch64"
              "darwin-x86_64"
              "linux-x86_64"
              "windows-x86_64"
            ] (_: entries);
          withFiles =
            files:
            rust.cli {
              inherit workspace files;
              crate = "tool";
            };
          toolWithFiles = withFiles (everyTarget {
            "libexec/tool/helper" = {
              source = "${helper}/bin/helper";
              notices = [ helperNotice ];
            };
            "share/tool" = declaredFile data;
          });
          # Every target keyed, with nothing extra.
          toolNothingExtra = withFiles (everyTarget { });
          # `files` that `rust.cli` refuses: evaluating `package` or the
          # target names stops.
          filesRefused =
            files:
            let
              cli = withFiles files;
            in
            !(builtins.tryEval (builtins.seq cli.package.drvPath (builtins.attrNames cli.release.targets)))
            .success;
          refusedFiles = {
            # This system's own target, or another target it builds, unkeyed.
            missing-native = builtins.removeAttrs (everyTarget { }) [
              "darwin-aarch64"
              "linux-x86_64"
            ];
            missing-cross = builtins.removeAttrs (everyTarget { }) [
              "darwin-x86_64"
              "windows-x86_64"
            ];
            unknown-target = everyTarget { } // {
              riscv = { };
            };
            absolute = everyTarget { "/libexec/tool/helper" = declaredFile helper; };
            empty-component = everyTarget { "libexec//helper" = declaredFile helper; };
            dot = everyTarget { "libexec/./helper" = declaredFile helper; };
            dot-dot = everyTarget { "../helper" = declaredFile helper; };
            trailing-slash = everyTarget { "libexec/tool/" = declaredFile helper; };
            on-binary = everyTarget { "bin/tool" = declaredFile helper; };
            above-binary = everyTarget { "bin" = declaredFile helper; };
            on-windows-binary = everyTarget { } // {
              windows-x86_64."bin/tool.exe" = declaredFile helper;
            };
            under-licenses = everyTarget { "share/licenses/tool/extra" = declaredFile helper; };
            on-generated = everyTarget { "share/man/man1/tool.1" = declaredFile helper; };
            above-generated = everyTarget { "share/zsh" = declaredFile data; };
            above-licenses = everyTarget { "share" = declaredFile data; };
            declared-overlap = everyTarget {
              "libexec/tool" = declaredFile data;
              "libexec/tool/helper" = declaredFile helper;
            };
            no-notices = everyTarget { "libexec/tool/helper".source = helper; };
            scalar-notices = everyTarget {
              "libexec/tool/helper" = {
                source = helper;
                notices = "LICENSE";
              };
            };
            no-source = everyTarget { "libexec/tool/helper".notices = [ ]; };
            unknown-attribute = everyTarget {
              "libexec/tool/helper" = declaredFile helper // {
                mode = "0755";
              };
            };
            scalar = "libexec/tool/helper";
          };
          # `fixture-notices/`, a Cargo workspace whose CLI `noticed` depends on
          # `cfg-if` 1.0.0, which ships its licence texts, and `pdqselect`
          # 0.1.0, which ships none: the workspace supplies its text under
          # `[workspace.metadata.np.license-texts]`. `noticed` declares MIT,
          # whose text is the workspace root's `LICENSE`.
          noticesRoot = ./fixture-notices;
          noticesWorkspace = rust.workspace {
            inherit pkgs system;
            root = noticesRoot;
          };
          noticed = rust.cli {
            workspace = noticesWorkspace;
            crate = "noticed";
          };
          # Without the workspace's table the build fails, naming pdqselect.
          noticesMissing = rust.notices {
            inherit (noticesWorkspace) craneLib;
            src = pkgs.lib.cleanSource noticesRoot;
            crate = "noticed";
            triple = "x86_64-unknown-linux-musl";
          };
          # `fixture-notices/invalid/<name>`: the same workspace with a table
          # `rust.cli` refuses at evaluation.
          refusedTexts =
            name:
            !(builtins.tryEval
              (rust.cli {
                workspace = noticesWorkspace // {
                  root = noticesRoot + "/invalid/${name}";
                };
                crate = "noticed";
              }).release.notices.linux-x86_64.drvPath
            ).success;
          shared = rust.library {
            inherit workspace;
            crate = "shared";
          };
          # The fixture's dev shell: `tool`'s test runs `git --version`, so the
          # `test` check passes only with the shell's inputs.
          devShell = pkgs.mkShell {
            packages = [
              workspace.toolchain
              pkgs.git
            ];
          };
          rustChecks = rust.checks { inherit workspace devShell; };
          # The release targets of `tool` on each build system.
          targets =
            {
              aarch64-darwin = [
                "darwin-aarch64"
                "darwin-x86_64"
              ];
              aarch64-linux = [ ];
              x86_64-linux = [
                "linux-x86_64"
                "windows-x86_64"
              ];
            }
            .${system};

          bun = typescript.workspace { inherit pkgs root; };
          api = typescript.backend {
            workspace = bun;
            package = "api";
          };
          sharedLibrary = typescript.library {
            workspace = bun;
            package = "shared";
          };
          typescriptChecks = typescript.checks { inherit pkgs root; };
          # A web build of `api`, eval-only: the backend URLs reach the build as
          # environment attributes. One backend has a `fly.toml`, one has none.
          backendUrls = typescript.backendUrls {
            inherit pkgs;
            backends = [
              {
                key = "VITE_API_TOOL_URL";
                config = builtins.toFile "fly.toml" "app = \"forge-tool\"\n";
              }
              {
                key = "VITE_API_MISSING_URL";
                config = root + "/crate/tool/deploy/fly.toml";
              }
            ];
          };
          web = typescript.web {
            workspace = bun;
            package = "api";
            inherit backendUrls;
          };

          fake = {
            url = "https://example.invalid/probe-${system}.tar.gz";
            sha256 = pkgs.lib.fakeHash;
          };
          probe =
            sources:
            tools.fetched {
              inherit pkgs sources;
              pname = "probe";
              version = "0.0.0";
              install = "mkdir -p $out";
            };
          missing = builtins.tryEval (probe { not-a-system = fake; }).drvPath;
          toolsFor =
            sources:
            builtins.mapAttrs
              (
                _: tool:
                tool {
                  inherit pkgs sources;
                  version = "0.0.0";
                }
              )
              {
                inherit (tools)
                  surrealdb
                  surrealkit
                  supabase
                  ;
              };

          # What `image` reads of a flake: `inputs.nixpkgs` and
          # `packages.x86_64-linux`. `site` stands in for a web's build.
          imageFlake = {
            inputs = { inherit nixpkgs; };
            packages.x86_64-linux = {
              tool = tool.package;
              api = api.package;
              site = pkgs.runCommand "site" { } "mkdir -p $out/client";
            };
          };
          images = {
            rust-backend = image {
              flake = imageFlake;
              piece = "tool";
              kind = "rust-backend";
              port = "3000";
            };
            rust-backend-with-site = image {
              flake = imageFlake;
              piece = "tool";
              kind = "rust-backend";
              port = "3000";
              site = "site";
            };
            typescript-backend = image {
              flake = imageFlake;
              piece = "api";
              kind = "typescript-backend";
              port = 3000;
            };
            web = image {
              flake = imageFlake;
              piece = "site";
              kind = "web";
              port = "8080";
            };
          };
          unknownKind =
            builtins.tryEval
              (image {
                flake = imageFlake;
                piece = "tool";
                kind = "cli";
                port = "3000";
              }).drvPath;

          # The release inspector, and the prefixes it judges
          # (`fixture-release/prefixes.py`): hand-made ELF, PE and Mach-O
          # files, so its Linux and Windows rules run on every system.
          inspect = lib.release.inspect { inherit pkgs; };
          inspectPrefixes = pkgs.runCommand "release-inspect-prefixes" {
            nativeBuildInputs = [ pkgs.python3 ];
          } "python3 ${./fixture-release/prefixes.py} $out";
          # `inspected <exit> <target> <prefix> <kind> [problem…]`: the
          # inspector on `<prefix>` as `tool`'s `<target>` exits `<exit>`
          # and reports exactly the problems given, each by its start.
          inspected = ''
            inspected() {
              status=$1 target=$2 prefix=$3 kind=$4
              shift 4
              if ${pkgs.lib.getExe inspect} "$target" "$prefix" tool "$kind" > report 2>&1; then
                actual=0
              else
                actual=$?
              fi
              [ "$actual" = "$status" ] || { echo "$prefix as $target exited $actual, not $status:" >&2; cat report >&2; exit 1; }
              for problem in "$@"; do
                grep -qF -- "  $problem" report || { echo "$prefix as $target does not report: $problem" >&2; cat report >&2; exit 1; }
              done
              [ "$(grep -c '^  ' report || true)" = "$#" ] || { echo "$prefix as $target reports more than $#:" >&2; cat report >&2; exit 1; }
            }
          '';
        in
        {
          checks = {
            # `tool` builds at its manifest's version and runs. Its prefix
            # holds `bin/tool`, its notices (no third-party package, no
            # licence of its own as it declares none, and the Rust standard
            # library's), and what its `--generate <kind>` prints for each
            # kind at nixpkgs' install path.
            rust-tool =
              assert expect "rust-tool version" tool.package.version "0.1.0";
              pkgs.runCommand "rust-tool" { } ''
                version=$(${tool.package}/bin/tool --version)
                [ "$version" = "tool 0.1.0" ] || { echo "tool --version printed: $version" >&2; exit 1; }
                layout=$(cd ${tool.package} && find . | LC_ALL=C sort | tr '\n' ' ')
                expected=". ./bin ./bin/tool ./share ./share/bash-completion ./share/bash-completion/completions ./share/bash-completion/completions/tool.bash ./share/elvish ./share/elvish/lib ./share/elvish/lib/tool.elv ./share/fish ./share/fish/vendor_completions.d ./share/fish/vendor_completions.d/tool.fish ./share/licenses ./share/licenses/tool ./share/licenses/tool/THIRD-PARTY-NOTICES ./share/licenses/tool/toolchain ./share/licenses/tool/toolchain/rust ./share/licenses/tool/toolchain/rust/COPYRIGHT-library.html ./share/man ./share/man/man1 ./share/man/man1/tool.1 ./share/powershell ./share/powershell/tool.ps1 ./share/zsh ./share/zsh/site-functions ./share/zsh/site-functions/_tool "
                [ "$layout" = "$expected" ] || { echo "tool's prefix holds: $layout" >&2; exit 1; }
                for generated in man:share/man/man1/tool.1 complete-bash:share/bash-completion/completions/tool.bash complete-zsh:share/zsh/site-functions/_tool complete-fish:share/fish/vendor_completions.d/tool.fish complete-powershell:share/powershell/tool.ps1 complete-elvish:share/elvish/lib/tool.elv; do
                  [ "$(cat ${tool.package}/''${generated#*:})" = "tool generated ''${generated%%:*}" ] \
                    || { echo "''${generated#*:} does not hold tool's ''${generated%%:*}" >&2; exit 1; }
                done
                grep -qx 'tool is built from no third-party package.' ${tool.package}/share/licenses/tool/THIRD-PARTY-NOTICES \
                  || { echo "tool's notices list a package" >&2; exit 1; }
                touch $out
              '';

            # The notices walker on prepared metadata
            # (`fixture-notices/walker-test.py`): texts found, missing, stale
            # and contradicted, byte-identical texts printed once, and the
            # crate's own licence.
            rust-notices-walker =
              pkgs.runCommand "rust-notices-walker" { nativeBuildInputs = [ pkgs.python3 ]; }
                ''
                  mkdir work
                  cd work
                  python3 ${./fixture-notices/walker-test.py} ${./lib/rust/notices.py}
                  touch $out
                '';

            # `noticed`'s notices for every target, built on this system:
            # cfg-if's own texts, pdqselect's supplied text, `noticed`'s own
            # licence from the workspace root, and the toolchain's notices
            # for each target. The release notices list every selected
            # target on every system, and a bad table stops evaluation.
            rust-notices =
              assert expect "rust-notices targets" (builtins.attrNames noticed.release.notices) [
                "darwin-aarch64"
                "darwin-x86_64"
                "linux-x86_64"
                "windows-x86_64"
              ];
              assert expect "rust-notices declared" (builtins.attrNames declared.release.notices) [
                "darwin-aarch64"
                "linux-x86_64"
              ];
              assert expect "rust-notices refused table"
                (map refusedTexts [
                  "missing"
                  "scalar"
                ])
                [
                  true
                  true
                ];
              pkgs.runCommand "rust-notices" { } ''
                check() {
                  dir=$1
                  shift
                  toolchain=$(cd $dir/toolchain && find . -type f | LC_ALL=C sort | tr '\n' ' ')
                  [ "$toolchain" = "$* " ] || { echo "$dir/toolchain holds: $toolchain" >&2; exit 1; }
                  for line in 'cfg-if 1.0.0' 'pdqselect 0.1.0' '  cfg-if 1.0.0: LICENSE-MIT' '  pdqselect 0.1.0: supplied by the workspace: pdqselect-LICENSE'; do
                    grep -qxF "$line" $dir/THIRD-PARTY-NOTICES || { echo "$dir/THIRD-PARTY-NOTICES lacks: $line" >&2; exit 1; }
                  done
                  grep -qF 'Permission is hereby granted' $dir/THIRD-PARTY-NOTICES || { echo "$dir lacks cfg-if's MIT text" >&2; exit 1; }
                  grep -qxF "$(cat ${noticesRoot + "/license-texts/pdqselect-LICENSE"})" $dir/THIRD-PARTY-NOTICES \
                    || { echo "$dir lacks pdqselect's supplied text" >&2; exit 1; }
                  cmp $dir/LICENSE ${noticesRoot + "/LICENSE"}
                }
                check ${noticed.release.notices.darwin-aarch64} ./rust/COPYRIGHT-library.html
                check ${noticed.release.notices.darwin-x86_64} ./rust/COPYRIGHT-library.html
                check ${noticed.release.notices.linux-x86_64} ./musl/COPYRIGHT ./rust/COPYRIGHT-library.html
                check ${noticed.release.notices.windows-x86_64} ./mingw-w64/COPYING.MinGW-w64-runtime.txt ./mingw-w64/winpthreads-COPYING ./rust/COPYRIGHT-library.html
                touch $out
              '';

            # Without the workspace's table, the build fails naming the
            # textless package, and only it.
            # A generator that prints nothing for one kind and exits 1 for
            # another fails, naming both and not the kind it answers.
            rust-generate-failing =
              pkgs.runCommand "rust-generate-failing"
                { failed = pkgs.testers.testBuildFailure declared.package.generated; }
                ''
                  log=$failed/testBuildFailure.log
                  grep -qxF '  man: printed nothing' $log || { cat $log >&2; exit 1; }
                  grep -qxF '  complete-bash: exited with status 1' $log || { cat $log >&2; exit 1; }
                  ! grep -qF 'complete-zsh' $log || { cat $log >&2; exit 1; }
                  touch $out
                '';

            rust-notices-missing =
              pkgs.runCommand "rust-notices-missing" { failed = pkgs.testers.testBuildFailure noticesMissing; }
                ''
                  log=$failed/testBuildFailure.log
                  grep -qF '  pdqselect 0.1.0 (Apache-2.0/MIT)' $log || { cat $log >&2; exit 1; }
                  grep -qF '[workspace.metadata.np.license-texts]' $log || { cat $log >&2; exit 1; }
                  ! grep -qF 'cfg-if 1.0.0 (' $log || { cat $log >&2; exit 1; }
                  touch $out
                '';

            # The library builds and installs nothing.
            rust-shared = shared.package;

            # The workspace's `build`, `clippy`, `fmt` and `test`; `test` needs
            # git from the dev shell.
            rust-checks =
              assert expect "rust-checks names" (builtins.attrNames rustChecks) [
                "build"
                "clippy"
                "fmt"
                "test"
              ];
              pkgs.linkFarm "rust-checks" rustChecks;

            # Eval-only: the release targets for this system of `tool`, of
            # `crate/declared` from its manifest or an argument, and the
            # names and declarations `rust.cli` refuses.
            rust-release-targets =
              assert expect "rust-release-targets" (builtins.attrNames tool.release.targets) targets;
              assert drvPaths tool.release.targets;
              assert expect "rust-release-targets subset" (builtins.attrNames linuxAndApple.release.targets)
                linuxAndAppleTargets;
              assert drvPaths linuxAndApple.release.targets;
              assert expect "rust-release-targets unknown" unknownTarget.success false;
              assert expect "rust-release-targets declared" (builtins.attrNames declared.release.targets)
                linuxAndAppleTargets;
              assert drvPaths declared.release.targets;
              assert expect "rust-release-targets declared overridden"
                (builtins.attrNames declaredOverridden.release.targets)
                declaredOverriddenTargets;
              assert drvPaths declaredOverridden.release.targets;
              assert expect "rust-release-targets declared empty" (refused "empty").success false;
              assert expect "rust-release-targets declared scalar" (refused "scalar").success false;
              assert expect "rust-release-targets declared unknown" (refused "strange").success false;
              # `[package.metadata.np] generate`: an empty list, a scalar, an
              # unknown kind or a repeated one stops evaluation of `package`
              # and of the targets; a crate without the key generates nothing.
              assert expect "rust-release-targets generate refused"
                (map
                  (crate: {
                    targets = (refused crate).success;
                    package = (refusedPackage crate).success;
                  })
                  [
                    "generate-empty"
                    "generate-scalar"
                    "generate-unknown"
                    "generate-duplicate"
                  ]
                )
                (
                  builtins.genList (_: {
                    targets = false;
                    package = false;
                  }) 4
                );
              assert expect "rust-release-targets no generate" noticed.package.generated null;
              # Declared files: every refusal on every system; on a system
              # with a target of its own, a full `files` evaluates, and
              # `{ }` for every target leaves `package` as it is without
              # `files`. A system with none refuses `files` for `package`.
              assert expect "rust-release-targets refused files" (builtins.attrNames (
                pkgs.lib.filterAttrs (_: files: !filesRefused files) refusedFiles
              )) [ ];
              assert
                if system == "aarch64-linux" then
                  expect "rust-release-targets files without a native target" (filesRefused (everyTarget { })) true
                else
                  drvPaths toolWithFiles.release.targets
                  && expect "rust-release-targets nothing extra" toolNothingExtra.package.drvPath tool.package.drvPath
                  &&
                    expect "rust-release-targets nothing extra targets"
                      (builtins.mapAttrs (_: target: target.drvPath) toolNothingExtra.release.targets)
                      (builtins.mapAttrs (_: target: target.drvPath) tool.release.targets);
              # Each target keeps its raw build as `binary`.
              assert drvPaths (builtins.mapAttrs (_: target: target.binary) tool.release.targets);
              evaluated "rust-release-targets";

            # The backend's bundle runs under bun and prints the greeting it
            # imports from the `shared` workspace member.
            typescript-api =
              assert expect "typescript-api name" api.package.name "api-0.2.0";
              pkgs.runCommand "typescript-api" { nativeBuildInputs = [ pkgs.bun ]; } ''
                export HOME=$TMPDIR
                output=$(bun ${api.package}/index.js)
                [ "$output" = "hello" ] || { echo "the api bundle printed: $output" >&2; exit 1; }
                touch $out
              '';

            # `tsc --build` type-checks the library. `crate/shared` also
            # exists, so its package is `typescript-shared`; `api` has no
            # crate and keeps its plain name.
            typescript-shared =
              assert expect "typescript-shared name" sharedLibrary.name "typescript-shared";
              assert expect "typescript library plain name"
                (typescript.library {
                  workspace = bun;
                  package = "api";
                }).name
                "api";
              sharedLibrary.package;

            # Eval-only: a web build carries each backend URL in its
            # environment, and leaves out a backend without `deploy/fly.toml`.
            typescript-web =
              assert expect "typescript-web backendUrls" backendUrls {
                VITE_API_TOOL_URL = "https://forge-tool.fly.dev";
              };
              assert expect "typescript-web environment" web.package.VITE_API_TOOL_URL
                "https://forge-tool.fly.dev";
              assert builtins.isString web.package.drvPath;
              evaluated "typescript-web";

            # Eval-only: the lint and format checks need the network.
            typescript-checks =
              assert expect "typescript-checks names" (builtins.attrNames typescriptChecks) [
                "typescript-build"
                "typescript-check"
              ];
              assert drvPaths typescriptChecks;
              evaluated "typescript-checks";

            # Eval-only: `fetched` picks this system's artefact and refuses a
            # system without one; each tool, and postgres, evaluates.
            tools =
              assert expect "tools url" (probe { ${system} = fake; }).src.url fake.url;
              assert expect "tools missing system" missing.success false;
              assert drvPaths (toolsFor {
                ${system} = fake;
              });
              assert builtins.isString (postgres { inherit pkgs; }).drvPath;
              evaluated "tools";
            # The release inspector on good and bad prefixes: a static ELF,
            # a dynamic or aarch64 one, a missing binary or notices, a #!
            # line or text into the store, a symlink, a file of another
            # target's format, a PE32 file, and a mingw runtime DLL imported
            # but not shipped beside the importer.
            release-inspect = pkgs.runCommand "release-inspect" { } (
              inspected
              + (
                let
                  prefix = name: "${inspectPrefixes}/${name}";
                  store = "/nix/store/00000000000000000000000000000000-glibc";
                in
                ''
                  inspected 0 linux-x86_64 ${prefix "linux-good"} cli
                  inspected 1 linux-x86_64 ${prefix "linux-dynamic"} cli \
                    "bin/tool: has a program interpreter (${store}/lib/ld-linux-x86-64.so.2)"
                  inspected 1 linux-x86_64 ${prefix "linux-aarch64"} cli "bin/tool: is not an x86-64 ELF file (AArch64)"
                  inspected 1 linux-x86_64 ${prefix "linux-no-binary"} cli "bin/tool: is missing"
                  inspected 1 linux-x86_64 ${prefix "linux-no-notices"} cli \
                    "share/licenses/tool/THIRD-PARTY-NOTICES: is missing or empty"
                  inspected 0 linux-x86_64 ${prefix "linux-no-notices"} flake
                  inspected 1 linux-x86_64 ${prefix "linux-empty-notices"} cli \
                    "share/licenses/tool/THIRD-PARTY-NOTICES: is missing or empty"
                  inspected 1 linux-x86_64 ${prefix "linux-shebang"} cli \
                    "libexec/tool/helper: has a #! line into /nix/store: #!${store}/bin/sh"
                  inspected 1 linux-x86_64 ${prefix "linux-store-text"} cli "share/tool/config: names /nix/store (line 2)"
                  inspected 1 linux-x86_64 ${prefix "linux-symlink"} cli "bin/link: is a symlink"
                  inspected 1 linux-x86_64 ${prefix "linux-pe"} cli \
                    "libexec/tool/helper.exe: is a PE file; only the windows-x86_64 archive may hold one"
                  inspected 1 darwin-aarch64 ${prefix "linux-good"} cli \
                    "bin/tool: is an ELF file; only the linux-x86_64 archive may hold one"
                  inspected 0 windows-x86_64 ${prefix "windows-good"} cli
                  inspected 1 windows-x86_64 ${prefix "windows-pthread"} cli \
                    "bin/tool.exe: imports libwinpthread-1.dll, a mingw runtime DLL the archive does not ship beside it"
                  inspected 0 windows-x86_64 ${prefix "windows-pthread-shipped"} cli
                  inspected 1 windows-x86_64 ${prefix "windows-pthread-elsewhere"} cli \
                    "bin/tool.exe: imports libwinpthread-1.dll"
                  inspected 1 windows-x86_64 ${prefix "windows-pe32"} cli "bin/tool.exe: is not a PE32+ x86-64 file"
                  inspected 1 windows-x86_64 ${prefix "windows-elf"} cli \
                    "libexec/tool/helper: is an ELF file; only the linux-x86_64 archive may hold one"
                  inspected 1 linux-x86_64 ${prefix "windows-good"} cli \
                    "bin/tool: is missing" "bin/tool.exe: is a PE file; only the windows-x86_64 archive may hold one"
                  ! ${pkgs.lib.getExe inspect} riscv ${prefix "linux-good"} tool cli 2> /dev/null || { echo "an unknown target passed" >&2; exit 1; }
                  ! ${pkgs.lib.getExe inspect} linux-x86_64 ${prefix "linux-good"} tool server 2> /dev/null || { echo "an unknown kind passed" >&2; exit 1; }
                ''
                # Off macOS, a Mach-O file cannot be inspected and is refused.
                + pkgs.lib.optionalString (!pkgs.stdenv.hostPlatform.isDarwin) ''
                  inspected 1 darwin-aarch64 ${prefix "darwin-macho"} cli \
                    "bin/tool: is a Mach-O file, which only macOS can inspect"
                ''
                + "touch $out\n"
              )
            );
          }
          // pkgs.lib.optionalAttrs (system == "aarch64-darwin") {
            # The release inspector's Mach-O rules on `tool`'s own Darwin
            # target, which passes, and copies of its binary that link a
            # store library, carry an LC_RPATH into the store, or were
            # changed after signing, and a bare Mach-O header, unsigned.
            # Copies are re-signed with nixpkgs' sigtool, and the inspector
            # verifies with `fixture-release/codesign.py`, a stand-in for
            # `codesign -v` on ad-hoc signed files, so the check never needs
            # the host's `/usr/bin/codesign` and runs the same in or out of
            # Nix's sandbox.
            release-inspect-darwin =
              pkgs.runCommand "release-inspect-darwin"
                {
                  nativeBuildInputs = [
                    pkgs.cctools
                    pkgs.darwin.sigtool
                    pkgs.python3
                  ];
                }
                (
                  inspected
                  + (
                    let
                      good = tool.release.targets.darwin-aarch64;
                      store = "/nix/store/00000000000000000000000000000000";
                    in
                    ''
                      cp -R ${good} bad
                      chmod -R u+w bad
                      mkdir bad/libexec
                      cp bad/bin/tool bad/libexec/linked
                      install_name_tool -change /usr/lib/libSystem.B.dylib ${store}-libSystem/lib/libSystem.B.dylib bad/libexec/linked
                      codesign -f -s - bad/libexec/linked
                      cp bad/bin/tool bad/libexec/rpath
                      install_name_tool -add_rpath ${store}-rpath/lib bad/libexec/rpath
                      codesign -f -s - bad/libexec/rpath
                      cp bad/bin/tool bad/libexec/modified
                      python3 -c 'import sys; d = bytearray(open(sys.argv[1], "rb").read()); d[0x4000] ^= 0xff; open(sys.argv[1], "wb").write(d)' bad/libexec/modified
                      mkdir host
                      printf '#!%s\nexec python3 %s "$@"\n' "$(command -v bash)" ${./fixture-release/codesign.py} > host/codesign
                      chmod +x host/codesign
                      export PATH=$PWD/host:$PATH
                      inspected 0 darwin-aarch64 ${good} cli
                      inspected 1 darwin-x86_64 ${good} cli "bin/tool: does not hold x86_64 (it holds: arm64)"
                      inspected 1 darwin-aarch64 bad cli \
                        "libexec/linked: links a library from /nix/store: ${store}-libSystem/lib/libSystem.B.dylib" \
                        "libexec/rpath: has an LC_RPATH into /nix/store: ${store}-rpath/lib" \
                        "libexec/modified: is not validly signed: libexec/modified: invalid signature (code or signature have been modified)"
                      inspected 1 darwin-aarch64 ${inspectPrefixes}/darwin-macho cli \
                        "bin/tool: is not validly signed: bin/tool: code object is not signed at all"
                      touch $out
                    ''
                  )
                );
          }
          // pkgs.lib.optionalAttrs (system == "x86_64-linux") {
            # Eval-only: the image of each kind, and a refused kind.
            image =
              assert drvPaths images;
              assert expect "image unknown kind" unknownKind.success false;
              evaluated "image";
          }
          // pkgs.lib.optionalAttrs (system == "x86_64-linux" || system == "aarch64-darwin") {
            # `tool`'s prefix with declared files: the helper executable, the
            # data directory copied with its link dereferenced, no symlink,
            # each file's notices under its path, and the binary that runs.
            rust-tool-files = pkgs.runCommand "rust-tool-files" { } ''
              cd ${toolWithFiles.package}
              layout=$(find . | LC_ALL=C sort | tr '\n' ' ')
              expected=". ./bin ./bin/tool ./libexec ./libexec/tool ./libexec/tool/helper ./share ./share/bash-completion ./share/bash-completion/completions ./share/bash-completion/completions/tool.bash ./share/elvish ./share/elvish/lib ./share/elvish/lib/tool.elv ./share/fish ./share/fish/vendor_completions.d ./share/fish/vendor_completions.d/tool.fish ./share/licenses ./share/licenses/tool ./share/licenses/tool/THIRD-PARTY-NOTICES ./share/licenses/tool/toolchain ./share/licenses/tool/toolchain/rust ./share/licenses/tool/toolchain/rust/COPYRIGHT-library.html ./share/man ./share/man/man1 ./share/man/man1/tool.1 ./share/powershell ./share/powershell/tool.ps1 ./share/tool ./share/tool/data.txt ./share/tool/link.txt ./share/zsh ./share/zsh/site-functions ./share/zsh/site-functions/_tool "
              [ "$layout" = "$expected" ] || { echo "the prefix holds: $layout" >&2; exit 1; }
              [ -z "$(find . -type l)" ] || { echo "the prefix holds a symlink" >&2; exit 1; }
              [ -x libexec/tool/helper ] || { echo "libexec/tool/helper is not executable" >&2; exit 1; }
              [ "$(cat share/tool/link.txt)" = data ] || { echo "share/tool/link.txt is not data.txt's text" >&2; exit 1; }
              [ "$(./bin/tool --version)" = "tool 0.1.0" ] || { echo "bin/tool does not run" >&2; exit 1; }
              sed -n '/^Declared files$/,$p' share/licenses/tool/THIRD-PARTY-NOTICES > $TMPDIR/declared
              diff ${
                builtins.toFile "declared" (
                  let
                    rule = pkgs.lib.fixedWidthString 75 "-" "";
                  in
                  "Declared files\n==============\n\n${rule}\nlibexec/tool/helper\n${rule}\n\nthe helper's licence\n\n${rule}\nshare/tool\n${rule}\n\nUnder tool's own licence.\n"
                )
              } $TMPDIR/declared || { echo "the declared files' notices differ" >&2; exit 1; }
              touch $out
            '';

            # Builds SurrealDB from the 4.0.1 pins np prescribes
            # (`surrealdb_package` in np's `surface/database/surreal/mod.rs`)
            # and runs it, so a change to the tarball layout or the Linux
            # loader fails here.
            surrealdb =
              let
                surrealdb = tools.surrealdb {
                  inherit pkgs;
                  version = "4.0.1";
                  sources = {
                    aarch64-darwin = {
                      url = "https://github.com/surrealdb/surrealdb/releases/download/v4.0.1/surreal-v4.0.1.darwin-arm64.tgz";
                      sha256 = "sha256-gu+dqVjMzL8Tp9hXQgjb7sLr9PhzKlECRsjXPvbjlH0=";
                    };
                    x86_64-linux = {
                      url = "https://github.com/surrealdb/surrealdb/releases/download/v4.0.1/surreal-v4.0.1.linux-amd64.tgz";
                      sha256 = "sha256-nZ0mMTvz8a7/0Gbe+Uk5MseQU/ybyo8bOfg9UR9lV30=";
                    };
                  };
                };
              in
              pkgs.runCommand "surrealdb" { } ''
                export HOME=$TMPDIR
                version=$(${surrealdb}/bin/surreal version)
                case "$version" in
                  4.0.1*) ;;
                  *) echo "surreal version printed: $version" >&2; exit 1 ;;
                esac
                touch $out
              '';

            # Builds the Supabase CLI from the 3.2.0 pins np prescribes
            # (`supabase_package` in np's `surface/database/postgres/mod.rs`)
            # and runs it, so a change to the tarball layout fails here.
            supabase =
              let
                supabase = tools.supabase {
                  inherit pkgs;
                  version = "3.2.0";
                  sources = {
                    aarch64-darwin = {
                      url = "https://github.com/supabase/cli/releases/download/v3.2.0/supabase_darwin_arm64.tar.gz";
                      sha256 = "sha256-yeJ82vhI8haHnfCjVPypbH5awNFSfZNLcw7GK6NIuG0=";
                    };
                    x86_64-linux = {
                      url = "https://github.com/supabase/cli/releases/download/v3.2.0/supabase_linux_amd64.tar.gz";
                      sha256 = "sha256-+4ixdagXVjUFvgLGCHIGC8uNXIaaGqVlbq6whdSi8eQ=";
                    };
                  };
                };
              in
              pkgs.runCommand "supabase" { } ''
                export HOME=$TMPDIR
                version=$(${supabase}/bin/supabase --version)
                [ "$version" = "3.2.0" ] || { echo "supabase --version printed: $version" >&2; exit 1; }
                touch $out
              '';
          };

          formatter = pkgs.nixfmt;

          # The release build gate. forge's product is `flake.lib`; this
          # package installs nothing. `npRelease` lists no archives: a
          # release publishes the note alone.
          packages.${piece.name} = pkgs.runCommand "${piece.name}-${piece.version}" { } "mkdir -p $out";
          legacyPackages.npRelease.${piece.name}.targets = { };
        };
    };
}
