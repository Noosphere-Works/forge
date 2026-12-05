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
          # library). `fixture/desktop/` is a second Cargo workspace, with a
          # desktop app.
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
            "libexec/tool/helper" = "${helper}/bin/helper";
            "share/tool" = data;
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
            absolute = everyTarget { "/libexec/tool/helper" = helper; };
            empty-component = everyTarget { "libexec//helper" = helper; };
            dot = everyTarget { "libexec/./helper" = helper; };
            dot-dot = everyTarget { "../helper" = helper; };
            trailing-slash = everyTarget { "libexec/tool/" = helper; };
            on-binary = everyTarget { "bin/tool" = helper; };
            above-binary = everyTarget { "bin" = helper; };
            on-windows-binary = everyTarget { } // {
              windows-x86_64."bin/tool.exe" = helper;
            };
            on-generated = everyTarget { "share/man/man1/tool.1" = helper; };
            above-generated = everyTarget { "share/zsh" = data; };
            above-share = everyTarget { "share" = data; };
            declared-overlap = everyTarget {
              "libexec/tool" = data;
              "libexec/tool/helper" = helper;
            };
            # An entry is its source, not an attribute set around it.
            attribute-set = everyTarget { "libexec/tool/helper".source = helper; };
            number = everyTarget { "libexec/tool/helper" = 1; };
            list = everyTarget { "libexec/tool/helper" = [ helper ]; };
            scalar = "libexec/tool/helper";
          };
          shared = rust.library {
            inherit workspace;
            crate = "shared";
          };

          # `fixture/desktop/`: a desktop app (`crate/app`, marked by
          # `[package.metadata.np.desktop]`, needing no window toolkit), a
          # CLI (`crate/cli`) and a library (`crate/library`) both depend on.
          desktopRoot = root + "/desktop";
          desktopWorkspace = rust.workspace {
            inherit pkgs system;
            root = desktopRoot;
          };
          # The workspace at `at` as a system a desktop app builds on sees
          # it, evaluated from any host.
          workspaceOn =
            system: at:
            rust.workspace {
              pkgs = nixpkgs.legacyPackages.${system};
              inherit system;
              root = at;
            };
          windowSystems = [
            "aarch64-darwin"
            "x86_64-linux"
          ];
          drvPathsOf = map (drv: drv.drvPath or (toString drv));
          # The derivations every input list of `drv` names.
          inputsOf =
            drv:
            drvPathsOf (
              drv.nativeBuildInputs or [ ]
              ++ drv.buildInputs or [ ]
              ++ drv.propagatedBuildInputs or [ ]
              ++ drv.propagatedNativeBuildInputs or [ ]
            );
          # On `system`, the desktop workspace's shared builds and every build
          # of its siblings, the cross targets' included.
          siblingsOn =
            system:
            let
              on = workspaceOn system desktopRoot;
              cli = rust.cli {
                workspace = on;
                crate = "cli";
              };
              binaries = [
                cli.package.binary
              ]
              ++ map (target: target.binary) (builtins.attrValues cli.release.targets);
            in
            [
              on.cargoArtifacts
              on.defaultPackage
              (rust.library {
                workspace = on;
                crate = "library";
              }).package
            ]
            ++ binaries
            ++ map (binary: binary.cargoArtifacts) binaries;
          # What the carrier holds on each system, as `window` gives it and as
          # the proofs settled it.
          carrierOn =
            system:
            let
              inherit ((workspaceOn system desktopRoot).window) devInputs runEnvironment;
            in
            {
              nativeBuildInputs = drvPathsOf devInputs.nativeBuildInputs;
              buildInputs = drvPathsOf devInputs.buildInputs;
              inherit runEnvironment;
            };
          carriers = {
            aarch64-darwin = {
              nativeBuildInputs = [ ];
              buildInputs = [ ];
              runEnvironment = { };
            };
            x86_64-linux =
              let
                linux = nixpkgs.legacyPackages.x86_64-linux;
              in
              {
                nativeBuildInputs = drvPathsOf [ linux.pkg-config ];
                buildInputs = drvPathsOf [
                  linux.libxkbcommon
                  linux.libxcb
                  linux.fontconfig
                ];
                runEnvironment = {
                  LD_LIBRARY_PATH = "${linux.wayland}/lib:${linux.vulkan-loader}/lib:${linux.libglvnd}/lib";
                  VK_DRIVER_FILES = "${linux.mesa}/share/vulkan/icd.d:/run/opengl-driver/share/vulkan/icd.d";
                };
              };
          };
          # The dependency build of the desktop workspace without leaving its
          # desktop app out: what the shared builds were before the kind.
          wholeArtifacts = desktopWorkspace.dependenciesOf desktopWorkspace.craneLib desktopWorkspace.commonArgs;
          # `rust.cli` on the desktop app, which it refuses.
          cliOnDesktop = rust.cli {
            workspace = desktopWorkspace;
            crate = "app";
          };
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

        in
        {
          checks = {
            # `tool` builds at its manifest's version and runs. Its prefix
            # holds `bin/tool` and what its `--generate <kind>` prints for
            # each kind at nixpkgs' install path.
            rust-tool =
              assert expect "rust-tool version" tool.package.version "0.1.0";
              pkgs.runCommand "rust-tool" { } ''
                version=$(${tool.package}/bin/tool --version)
                [ "$version" = "tool 0.1.0" ] || { echo "tool --version printed: $version" >&2; exit 1; }
                layout=$(cd ${tool.package} && find . | LC_ALL=C sort | tr '\n' ' ')
                expected=". ./bin ./bin/tool ./share ./share/bash-completion ./share/bash-completion/completions ./share/bash-completion/completions/tool.bash ./share/elvish ./share/elvish/lib ./share/elvish/lib/tool.elv ./share/fish ./share/fish/vendor_completions.d ./share/fish/vendor_completions.d/tool.fish ./share/man ./share/man/man1 ./share/man/man1/tool.1 ./share/powershell ./share/powershell/tool.ps1 ./share/zsh ./share/zsh/site-functions ./share/zsh/site-functions/_tool "
                [ "$layout" = "$expected" ] || { echo "tool's prefix holds: $layout" >&2; exit 1; }
                for generated in man:share/man/man1/tool.1 complete-bash:share/bash-completion/completions/tool.bash complete-zsh:share/zsh/site-functions/_tool complete-fish:share/fish/vendor_completions.d/tool.fish complete-powershell:share/powershell/tool.ps1 complete-elvish:share/elvish/lib/tool.elv; do
                  [ "$(cat ${tool.package}/''${generated#*:})" = "tool generated ''${generated%%:*}" ] \
                    || { echo "''${generated#*:} does not hold tool's ''${generated%%:*}" >&2; exit 1; }
                done
                touch $out
              '';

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

            # The library builds and installs nothing.
            rust-shared = shared.package;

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
              # `crate/shared` lists no `generate` kinds; only its manifest is read.
              assert expect "rust-release-targets no generate"
                (rust.cli {
                  inherit workspace;
                  crate = "shared";
                }).package.generated
                null;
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
              # A crate with `[package.metadata.np.desktop]` is a desktop app:
              # `rust.cli` stops evaluation of its `package` and its targets,
              # and builds its unmarked sibling.
              assert expect "rust-release-targets desktop refused"
                {
                  package = (builtins.tryEval cliOnDesktop.package.drvPath).success;
                  targets = (builtins.tryEval (builtins.attrNames cliOnDesktop.release.targets)).success;
                }
                {
                  package = false;
                  targets = false;
                };
              assert builtins.isString
                (rust.cli {
                  workspace = desktopWorkspace;
                  crate = "cli";
                }).package.drvPath;
              evaluated "rust-release-targets";

            # Eval-only, for each system a desktop app builds on, from any
            # host. Without a desktop app, the shared builds are the
            # dependency build of `commonArgs` and the package built on it, as
            # before the kind. With one, they take `--workspace` and exclude
            # it, every sibling build uses them or its own, and none takes a
            # window input. The carrier holds the proofs' lists; a system the
            # kind does not build on has none.
            rust-window =
              assert builtins.all (
                system:
                let
                  plain = workspaceOn system root;
                  plainArtifacts = plain.dependenciesOf plain.craneLib plain.commonArgs;
                  on = workspaceOn system desktopRoot;
                  window = carrierOn system;
                  windowInputs = window.nativeBuildInputs ++ window.buildInputs;
                  piece =
                    crate:
                    (rust.cli {
                      workspace = on;
                      inherit crate;
                    }).package.binary;
                in
                expect "rust-window ${system} members"
                  {
                    plain = plain.window.members;
                    desktop = on.window.members;
                  }
                  {
                    plain = [ ];
                    desktop = [ "app" ];
                  }
                &&
                  expect "rust-window ${system} identity"
                    {
                      cargoArtifacts = plain.cargoArtifacts.drvPath;
                      defaultPackage = plain.defaultPackage.drvPath;
                    }
                    {
                      cargoArtifacts = plainArtifacts.drvPath;
                      defaultPackage =
                        (plain.craneLib.buildPackage (plain.commonArgs // { cargoArtifacts = plainArtifacts; })).drvPath;
                    }
                &&
                  expect "rust-window ${system} shared builds"
                    (map (drv: pkgs.lib.hasInfix "--locked --workspace --exclude app " drv.buildPhase) [
                      on.cargoArtifacts
                      on.defaultPackage
                      plain.cargoArtifacts
                      plain.defaultPackage
                    ])
                    [
                      true
                      true
                      false
                      false
                    ]
                &&
                  expect "rust-window ${system} sibling artefacts" (piece "cli").cargoArtifacts.drvPath
                    on.cargoArtifacts.drvPath
                && expect "rust-window ${system} carrier" window carriers.${system}
                && expect "rust-window ${system} siblings' window inputs" (builtins.filter (
                  drv: builtins.any (input: builtins.elem input windowInputs) (inputsOf drv)
                ) (siblingsOn system)) [ ]
              ) windowSystems;
              assert expect "rust-window aarch64-linux"
                {
                  members = (workspaceOn "aarch64-linux" desktopRoot).window.members;
                  devInputs =
                    (builtins.tryEval (workspaceOn "aarch64-linux" desktopRoot).window.devInputs.drvPath).success;
                  runEnvironment =
                    (builtins.tryEval (workspaceOn "aarch64-linux" desktopRoot).window.runEnvironment).success;
                }
                {
                  members = [ "app" ];
                  devInputs = false;
                  runEnvironment = false;
                };
              evaluated "rust-window";

            # The desktop workspace's dependency build compiles its siblings and
            # not its desktop app, which the same build without the exclusion
            # does compile; its package installs the CLI alone.
            rust-window-artefacts =
              pkgs.runCommand "rust-window-artefacts" { nativeBuildInputs = [ pkgs.zstd ]; }
                ''
                  # The targets a dependency build compiled, by name: each
                  # leaves a `bin-<name>` or `lib-<name>` fingerprint.
                  compiled() {
                    tar --zstd -tf "$1/target.tar.zst" > listing
                    { grep fingerprint listing || true; } | { grep -oE '/(bin|lib)-[A-Za-z0-9_]+$' || true; } \
                      | sed 's|^/[a-z]*-||' | LC_ALL=C sort -u | tr '\n' ' '
                  }
                  shared=$(compiled ${desktopWorkspace.cargoArtifacts})
                  [ "$shared" = "cli library " ] || { echo "the shared dependency build compiled: $shared" >&2; exit 1; }
                  whole=$(compiled ${wholeArtifacts})
                  [ "$whole" = "app cli library " ] || { echo "the dependency build without the exclusion compiled: $whole" >&2; exit 1; }
                  installed=$(cd ${desktopWorkspace.defaultPackage}/bin && ls | tr '\n' ' ')
                  [ "$installed" = "cli " ] || { echo "the shared package installs: $installed" >&2; exit 1; }
                  touch $out
                '';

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
            # and the binary that runs.
            rust-tool-files = pkgs.runCommand "rust-tool-files" { } ''
              cd ${toolWithFiles.package}
              layout=$(find . | LC_ALL=C sort | tr '\n' ' ')
              expected=". ./bin ./bin/tool ./libexec ./libexec/tool ./libexec/tool/helper ./share ./share/bash-completion ./share/bash-completion/completions ./share/bash-completion/completions/tool.bash ./share/elvish ./share/elvish/lib ./share/elvish/lib/tool.elv ./share/fish ./share/fish/vendor_completions.d ./share/fish/vendor_completions.d/tool.fish ./share/man ./share/man/man1 ./share/man/man1/tool.1 ./share/powershell ./share/powershell/tool.ps1 ./share/tool ./share/tool/data.txt ./share/tool/link.txt ./share/zsh ./share/zsh/site-functions ./share/zsh/site-functions/_tool "
              [ "$layout" = "$expected" ] || { echo "the prefix holds: $layout" >&2; exit 1; }
              [ -z "$(find . -type l)" ] || { echo "the prefix holds a symlink" >&2; exit 1; }
              [ -x libexec/tool/helper ] || { echo "libexec/tool/helper is not executable" >&2; exit 1; }
              [ "$(cat share/tool/link.txt)" = data ] || { echo "share/tool/link.txt is not data.txt's text" >&2; exit 1; }
              [ "$(./bin/tool --version)" = "tool 0.1.0" ] || { echo "bin/tool does not run" >&2; exit 1; }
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
