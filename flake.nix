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

          # `rust.desktop` on the desktop app. It needs no window toolkit, so
          # the bundle and the prefix are tested around an executable that
          # builds in seconds, where a toolkit build takes minutes. Its title,
          # `Forge Café Demo`, is 15 characters in 16 bytes, with a space.
          desktopOn =
            {
              system,
              crate ? "app",
              files ? { },
              at ? desktopRoot,
            }:
            rust.desktop {
              workspace = workspaceOn system at;
              inherit crate files;
            };
          # On this host: the app with a helper tool (the sibling CLI's
          # portable macOS build) and a resource directory in its bundle, and
          # a helper and a data directory in its Linux prefix.
          desktopCli = rust.cli {
            workspace = desktopWorkspace;
            crate = "cli";
          };
          desktopFiles = {
            darwin-aarch64 =
              pkgs.lib.optionalAttrs (system == "aarch64-darwin") {
                "Helpers/cli" = "${desktopCli.release.targets.darwin-aarch64}/bin/cli";
              }
              // {
                "Resources/data" = data;
              };
            linux-x86_64 = {
              "libexec/app/helper" = "${helper}/bin/helper";
              "share/app" = data;
            };
          };
          desktopApp = rust.desktop {
            workspace = desktopWorkspace;
            crate = "app";
            files = desktopFiles;
          };
          # The Linux prefix as a release target: architecture-free files,
          # assembled here with this host's tools so that a Mac builds it too.
          desktopSkeleton =
            (rust.desktop {
              workspace = rust.workspace {
                inherit pkgs;
                system = "x86_64-linux";
                root = desktopRoot;
              };
              crate = "app";
              files = desktopFiles;
            }).release.targets.linux-x86_64;
          # The bundle with `files`, built to fail where code lies outside
          # Apple's places.
          misplacedBundle =
            entries:
            pkgs.testers.testBuildFailure
              (rust.desktop {
                workspace = desktopWorkspace;
                crate = "app";
                files.darwin-aarch64 = entries;
              }).release.targets.darwin-aarch64;
          # What the bundle's Info.plist holds, key by key.
          plistKeys = {
            CFBundleExecutable = "app";
            CFBundleIdentifier = "org.example.forge-app";
            CFBundleName = "Forge Café Demo";
            CFBundleDisplayName = "Forge Café Demo";
            CFBundleShortVersionString = "0.1.0";
            CFBundleVersion = "0.1.0";
            CFBundlePackageType = "APPL";
            CFBundleIconFile = "AppIcon";
            CFBundleInfoDictionaryVersion = "6.0";
            LSMinimumSystemVersion = pkgs.stdenv.hostPlatform.darwinMinVersion;
          };
          # `fixture/invalid/crate/<crate>`, as a desktop app on `system`.
          invalidDesktop =
            system: crate:
            rust.desktop {
              workspace = workspaceOn system root // {
                root = root + "/invalid";
              };
              inherit crate;
            };
          # Whether `piece`'s `package` or its target names stop evaluation:
          # the manifest's and `files`' checks, which both run first. Neither
          # reaches the build, so a missing icon cannot stand in for a refusal.
          refusedOn =
            piece:
            !(builtins.tryEval (builtins.seq piece.package.name (builtins.attrNames piece.release.targets)))
            .success;
          # `files` that `rust.desktop` refuses on each system.
          refusedDesktopFiles = {
            aarch64-darwin = {
              missing = {
                linux-x86_64 = { };
              };
              unknown-target = {
                darwin-aarch64 = { };
                windows-x86_64 = { };
              };
              scalar = "Helpers/cli";
              on-executable = {
                darwin-aarch64."MacOS/helper" = helper;
              };
              on-plist = {
                darwin-aarch64."Info.plist" = helper;
              };
              on-icon = {
                darwin-aarch64."Resources/AppIcon.icns" = helper;
              };
              on-seal = {
                darwin-aarch64."_CodeSignature/x" = helper;
              };
              above-icon = {
                darwin-aarch64."Resources" = data;
              };
              helper-folder = {
                darwin-aarch64."Helpers/app/helper" = helper;
              };
              outside-places = {
                darwin-aarch64."libexec/app/helper" = helper;
              };
              bare-frameworks = {
                darwin-aarch64."Frameworks" = data;
              };
              bad-path = {
                darwin-aarch64."Resources/../MacOS/x" = helper;
              };
            };
            x86_64-linux = {
              missing = {
                darwin-aarch64 = { };
              };
              unknown-target = {
                linux-x86_64 = { };
                windows-x86_64 = { };
              };
              on-binary = {
                linux-x86_64."bin/app" = helper;
              };
              on-entry = {
                linux-x86_64."share/applications/app.desktop" = helper;
              };
              on-icon = {
                linux-x86_64."share/icons/hicolor/512x512/apps/app.png" = helper;
              };
              above-icon = {
                linux-x86_64."share/icons" = data;
              };
            };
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

            # Eval-only, for each system a desktop app builds on, from any
            # host. The app's own target alone; its build on dependencies of
            # its own with the window's inputs (on macOS joined with
            # `portableDarwin`'s, not replaced by them); on Linux the release
            # skeleton's `native` values and a run path to what the window
            # opens. Every refused manifest, `files` entry and recipe stops
            # evaluation, and a system the kind does not build on, or a piece
            # that does not target this one, has an empty `package`.
            rust-desktop =
              let
                emptyPackage = piece: piece.package.buildCommand or null == "mkdir -p $out";
                refusedManifests = [
                  "desktop-scalar"
                  "desktop-untitled"
                  "desktop-long-title"
                  "desktop-slash-title"
                  "desktop-control-title"
                  "desktop-identifier"
                  "desktop-generate"
                  "desktop-cli-target"
                ];
              in
              assert builtins.all (
                system:
                let
                  on = workspaceOn system desktopRoot;
                  app = desktopOn { inherit system; };
                  native =
                    {
                      aarch64-darwin = "darwin-aarch64";
                      x86_64-linux = "linux-x86_64";
                    }
                    .${system};
                  binary = app.package.binary;
                  # A window input `portableDarwin` would drop if merged over.
                  marker = pkgs.writeText "window-input" "";
                  marked =
                    (rust.desktop {
                      workspace = on // {
                        window = on.window // {
                          devInputs = on.window.devInputs // {
                            nativeBuildInputs = [ marker ];
                          };
                        };
                      };
                      crate = "app";
                    }).package.binary;
                  windowInputs = drvPathsOf (
                    on.window.devInputs.nativeBuildInputs ++ on.window.devInputs.buildInputs
                  );
                in
                expect "rust-desktop ${system} targets" (builtins.attrNames app.release.targets) [ native ]
                &&
                  expect "rust-desktop ${system} build"
                    {
                      package = pkgs.lib.hasInfix "--locked --package app" binary.buildPhase;
                      artefacts = pkgs.lib.hasInfix "--locked --package app" binary.cargoArtifacts.buildPhase;
                      shared = binary.cargoArtifacts.drvPath == on.cargoArtifacts.drvPath;
                      window = builtins.all (input: builtins.elem input (inputsOf binary)) windowInputs;
                      artefactsWindow = builtins.all (
                        input: builtins.elem input (inputsOf binary.cargoArtifacts)
                      ) windowInputs;
                    }
                    {
                      package = true;
                      artefacts = true;
                      shared = false;
                      window = true;
                      artefactsWindow = true;
                    }
                && (
                  if system == "aarch64-darwin" then
                    expect "rust-desktop aarch64-darwin bundle"
                      {
                        target = app.release.targets.darwin-aarch64.bundle;
                        package = app.package.bundle;
                        binary = app.release.targets.darwin-aarch64.binary.drvPath == binary.drvPath;
                        joined = map (input: builtins.elem input (inputsOf marked)) (drvPathsOf [
                          marker
                          (nixpkgs.legacyPackages.aarch64-darwin.darwin.autoSignDarwinBinariesHook)
                        ]);
                      }
                      {
                        target = "Forge Café Demo.app";
                        package = "Forge Café Demo.app";
                        binary = true;
                        joined = [
                          true
                          true
                        ];
                      }
                  else
                    expect "rust-desktop x86_64-linux prefix"
                      {
                        native = builtins.removeAttrs app.release.targets.linux-x86_64.native [
                          "toolchain"
                          "vendor"
                          "rustflags"
                        ];
                        toolchain = app.release.targets.linux-x86_64.native.toolchain.drvPath == on.buildToolchain.drvPath;
                        vendor = builtins.isString app.release.targets.linux-x86_64.native.vendor.drvPath;
                        # The vendored crates' store path is remapped away.
                        rustflags =
                          app.release.targets.linux-x86_64.native.rustflags
                          == "-C linker-features=-lld --remap-path-prefix=${app.release.targets.linux-x86_64.native.vendor}=/cargo/vendor";
                        runPath = pkgs.lib.hasInfix (builtins.unsafeDiscardStringContext "patchelf --add-rpath ${pkgs.lib.escapeShellArg on.window.runEnvironment.LD_LIBRARY_PATH} \"$out/bin/app\"") binary.postFixup;
                        packageBinary = app.package.binary.drvPath == binary.drvPath;
                      }
                      {
                        native = {
                          crate = "app";
                          triple = "x86_64-unknown-linux-gnu";
                          runner = "ubuntu-22.04";
                          glibc = "2.35";
                          packages = [
                            "libxkbcommon-dev"
                            "libxkbcommon-x11-dev"
                            "libxcb1-dev"
                            "libfontconfig-dev"
                          ];
                          runtime = [
                            "libxkbcommon0"
                            "libxkbcommon-x11-0"
                            "libxcb1"
                            "libvulkan1"
                            "libwayland-client0"
                            "libx11-xcb1"
                            "libegl1"
                          ];
                          needed = [
                            "libxcb.so.1"
                            "libxkbcommon.so.0"
                            "libxkbcommon-x11.so.0"
                            "libgcc_s.so.1"
                            "libm.so.6"
                            "libc.so.6"
                            "ld-linux-x86-64.so.2"
                          ];
                        };
                        toolchain = true;
                        vendor = true;
                        rustflags = true;
                        runPath = true;
                        packageBinary = true;
                      }
                )
                # `{ }` for this system's target leaves `package` as it is.
                &&
                  expect "rust-desktop ${system} nothing extra"
                    (desktopOn {
                      inherit system;
                      files.${native} = { };
                    }).package.drvPath
                    app.package.drvPath
                # Every refused manifest, on `package` and on the targets.
                && expect "rust-desktop ${system} refused manifests" (builtins.filter (
                  crate: !refusedOn (invalidDesktop system crate)
                ) refusedManifests) [ ]
                # Without `identifier`, a Mac refuses to build the bundle; Linux
                # builds without one.
                &&
                  expect "rust-desktop ${system} identifier"
                    {
                      anonymous = refusedOn (invalidDesktop system "desktop-anonymous");
                      darwinOnly = refusedOn (invalidDesktop system "desktop-darwin");
                    }
                    (
                      if system == "aarch64-darwin" then
                        {
                          anonymous = true;
                          darwinOnly = true;
                        }
                      else
                        {
                          anonymous = false;
                          darwinOnly = false;
                        }
                    )
                # Refused `files`, each alone; a valid set evaluates.
                && expect "rust-desktop ${system} refused files" (builtins.attrNames (
                  pkgs.lib.filterAttrs (
                    _: files:
                    !refusedOn (desktopOn {
                      inherit system files;
                    })
                  ) refusedDesktopFiles.${system}
                )) [ ]
                && drvPaths (
                  let
                    piece = desktopOn {
                      inherit system;
                      files.${native} = {
                        ${if system == "aarch64-darwin" then "Helpers/helper" else "libexec/app/helper"} = helper;
                        ${if system == "aarch64-darwin" then "Frameworks/Data.framework" else "share/app"} = data;
                      };
                    };
                  in
                  {
                    inherit (piece) package;
                  }
                  // piece.release.targets
                )
              ) windowSystems;
              # A piece that targets only macOS has nothing to build on Linux.
              assert expect "rust-desktop off-target piece"
                (
                  let
                    piece = invalidDesktop "x86_64-linux" "desktop-darwin";
                  in
                  {
                    targets = builtins.attrNames piece.release.targets;
                    package = emptyPackage piece;
                  }
                )
                {
                  targets = [ ];
                  package = true;
                };
              # A system the kind does not build on: no target, an empty package.
              assert expect "rust-desktop aarch64-linux"
                (
                  let
                    piece = desktopOn { system = "aarch64-linux"; };
                  in
                  {
                    targets = builtins.attrNames piece.release.targets;
                    package = emptyPackage piece;
                  }
                )
                {
                  targets = [ ];
                  package = true;
                };
              # Each recipe refuses the other kind: `rust.desktop` an unmarked
              # crate, `rust.backend` and `rust.library` the app.
              assert expect "rust-desktop recipes refused"
                {
                  desktop = refusedOn (desktopOn {
                    system = "x86_64-linux";
                    crate = "cli";
                  });
                  backend =
                    (builtins.tryEval
                      (rust.backend {
                        workspace = desktopWorkspace;
                        crate = "app";
                      }).package.drvPath
                    ).success;
                  library =
                    (builtins.tryEval
                      (rust.library {
                        workspace = desktopWorkspace;
                        crate = "app";
                      }).package.drvPath
                    ).success;
                }
                {
                  desktop = true;
                  backend = false;
                  library = false;
                };
              assert builtins.isString
                (rust.backend {
                  workspace = desktopWorkspace;
                  crate = "cli";
                }).package.drvPath;
              evaluated "rust-desktop";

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

            # The desktop app's Linux release target, the prefix around the
            # binary the release job builds: the launcher entry named for the
            # crate, the icon at 512x512, the declared files, no `bin/` and
            # no symlink.
            rust-desktop-skeleton =
              pkgs.runCommand "rust-desktop-skeleton" { nativeBuildInputs = [ pkgs.file ]; }
                ''
                  cd ${desktopSkeleton}
                  layout=$(find . | LC_ALL=C sort | tr '\n' ' ')
                  expected=". ./libexec ./libexec/app ./libexec/app/helper ./share ./share/app ./share/app/data.txt ./share/app/link.txt ./share/applications ./share/applications/app.desktop ./share/icons ./share/icons/hicolor ./share/icons/hicolor/512x512 ./share/icons/hicolor/512x512/apps ./share/icons/hicolor/512x512/apps/app.png "
                  [ "$layout" = "$expected" ] || { echo "the prefix holds: $layout" >&2; exit 1; }
                  [ -z "$(find . -type l)" ] || { echo "the prefix holds a symlink" >&2; exit 1; }
                  [ -x libexec/app/helper ] || { echo "libexec/app/helper is not executable" >&2; exit 1; }
                  printf '%s\n' '[Desktop Entry]' Type=Application 'Name=Forge Café Demo' Exec=app Icon=app StartupWMClass=app Terminal=false > "$TMPDIR/expected.desktop"
                  cmp share/applications/app.desktop "$TMPDIR/expected.desktop" || { cat share/applications/app.desktop >&2; exit 1; }
                  case $(file -b share/icons/hicolor/512x512/apps/app.png) in
                    "PNG image data, 512 x 512, 8-bit/color RGBA"*) ;;
                    *) echo "the icon is: $(file -b share/icons/hicolor/512x512/apps/app.png)" >&2; exit 1 ;;
                  esac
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
          }
          // pkgs.lib.optionalAttrs (system == "aarch64-darwin") {
            # The app's bundle, from the release target and in `package`.
            # `Info.plist` holds every key with its value; `MacOS/` holds the
            # app alone; the declared helper tool sits flat in `Helpers/` and
            # runs; the icon is an icns; nothing is a symlink; every Mach-O
            # file is arm64 and links only macOS's own libraries. `package`
            # holds the same bundle under `Applications/`, with `bin/app`
            # starting its executable.
            rust-desktop-bundle =
              let
                bundle = desktopApp.release.targets.darwin-aarch64;
                app = "${bundle}/Forge Café Demo.app";
              in
              assert expect "rust-desktop-bundle name" bundle.bundle "Forge Café Demo.app";
              pkgs.runCommand "rust-desktop-bundle"
                {
                  nativeBuildInputs = [
                    pkgs.file
                    pkgs.libxml2
                  ];
                }
                (
                  ''
                    cd ${bundle}
                    layout=$(find . | LC_ALL=C sort | tr '\n' '|')
                    expected=".|./Forge Café Demo.app|./Forge Café Demo.app/Contents|./Forge Café Demo.app/Contents/Helpers|./Forge Café Demo.app/Contents/Helpers/cli|./Forge Café Demo.app/Contents/Info.plist|./Forge Café Demo.app/Contents/MacOS|./Forge Café Demo.app/Contents/MacOS/app|./Forge Café Demo.app/Contents/Resources|./Forge Café Demo.app/Contents/Resources/AppIcon.icns|./Forge Café Demo.app/Contents/Resources/data|./Forge Café Demo.app/Contents/Resources/data/data.txt|./Forge Café Demo.app/Contents/Resources/data/link.txt|"
                    [ "$layout" = "$expected" ] || { echo "the bundle holds: $layout" >&2; exit 1; }
                    [ -z "$(find . -type l)" ] || { echo "the bundle holds a symlink" >&2; exit 1; }

                    plist="${app}/Contents/Info.plist"
                    [ "$(xmllint --xpath 'count(/plist/dict/key)' "$plist")" = 11 ] \
                      || { echo "Info.plist holds other keys:" >&2; cat "$plist" >&2; exit 1; }
                    value() {
                      xmllint --xpath "string(/plist/dict/key[.='$1']/following-sibling::*[1])" "$plist"
                    }
                  ''
                  + pkgs.lib.concatStrings (
                    pkgs.lib.mapAttrsToList (key: expected: ''
                      [ "$(value ${key})" = ${pkgs.lib.escapeShellArg expected} ] \
                        || { echo "Info.plist ${key} is $(value ${key})" >&2; exit 1; }
                    '') plistKeys
                  )
                  + ''
                    [ "$(xmllint --xpath "name(/plist/dict/key[.='NSHighResolutionCapable']/following-sibling::*[1])" "$plist")" = true ] \
                      || { echo "Info.plist NSHighResolutionCapable is not true" >&2; exit 1; }

                    case $(file -b "${app}/Contents/Resources/AppIcon.icns") in
                      "Mac OS X icon"*) ;;
                      *) echo "AppIcon.icns is: $(file -b "${app}/Contents/Resources/AppIcon.icns")" >&2; exit 1 ;;
                    esac

                    code=0
                    while IFS= read -r path; do
                      case $(file -b "$path") in
                        "Mach-O 64-bit arm64 executable"*) code=$((code + 1)) ;;
                        *Mach-O*) echo "$path is not an arm64 executable: $(file -b "$path")" >&2; exit 1 ;;
                        *) continue ;;
                      esac
                      if otool -L "$path" | tail -n +2 | grep -vE '^[[:space:]]+(/usr/lib/|/System/Library/)'; then
                        echo "$path links a library outside macOS:" >&2
                        otool -L "$path" >&2
                        exit 1
                      fi
                    done < <(find . -type f)
                    [ "$code" = 2 ] || { echo "the bundle holds $code Mach-O executables, not 2" >&2; exit 1; }

                    [ "$("${app}/Contents/MacOS/app")" = "hello from app" ] || { echo "MacOS/app does not run" >&2; exit 1; }
                    [ "$("${app}/Contents/Helpers/cli")" = "hello from cli" ] || { echo "Helpers/cli does not run" >&2; exit 1; }

                    cd ${desktopApp.package}
                    layout=$(find . -maxdepth 2 | LC_ALL=C sort | tr '\n' '|')
                    [ "$layout" = ".|./Applications|./Applications/Forge Café Demo.app|./bin|./bin/app|" ] \
                      || { echo "the package holds: $layout" >&2; exit 1; }
                    diff -r "${app}" "Applications/Forge Café Demo.app"
                    [ "$(readlink bin/app)" = "../Applications/Forge Café Demo.app/Contents/MacOS/app" ] \
                      || { echo "bin/app links to $(readlink bin/app)" >&2; exit 1; }
                    [ "$(./bin/app)" = "hello from app" ] || { echo "bin/app does not run" >&2; exit 1; }
                    touch $out
                  ''
                );

            # The bundle step judges each file by its type, since codesign
            # does not police placement: Mach-O code in `Resources/`, a file
            # in `Helpers/` that is not Mach-O, and a folder in `Helpers/` each
            # fail the build, naming the path.
            rust-desktop-misplaced =
              pkgs.runCommand "rust-desktop-misplaced"
                {
                  resources = misplacedBundle {
                    "Resources/cli" = "${desktopCli.release.targets.darwin-aarch64}/bin/cli";
                  };
                  script = misplacedBundle { "Helpers/helper" = "${helper}/bin/helper"; };
                  folder = misplacedBundle { "Helpers/tools" = "${desktopCli.release.targets.darwin-aarch64}/bin"; };
                }
                ''
                  grep -qxF '  Resources/cli: Mach-O code goes in Helpers/ (helper tools, flat) or under Frameworks/' $resources/testBuildFailure.log \
                    || { cat $resources/testBuildFailure.log >&2; exit 1; }
                  grep -qxF '  Helpers/helper: Helpers/ holds helper tools, Mach-O code, and this is not' $script/testBuildFailure.log \
                    || { cat $script/testBuildFailure.log >&2; exit 1; }
                  grep -qxF '  Helpers/tools: Helpers/ is flat, holding helper tools alone' $folder/testBuildFailure.log \
                    || { cat $folder/testBuildFailure.log >&2; exit 1; }
                  touch $out
                '';

            # The release inspector on the app's bundle, sealed as the release
            # job seals it (`codesign --force --sign - --timestamp=none`): the
            # bundle passes, and each fault fails it with its own one problem
            # (a second entry beside the bundle, a missing Info.plist key, a
            # store library, Mach-O code in `Contents/libexec/`, a second file
            # in `MacOS/`, a seal broken after sealing, code needing a newer
            # macOS than the plist's minimum). The CLI's prefix still passes
            # under the CLI's rules, and a desktop app is refused for
            # `windows-x86_64`. `codesign` and `plutil` are macOS's own, as on
            # the release runner, so a sandboxed builder must be relaxed.
            release-inspect-desktop =
              let
                bundle = desktopApp.release.targets.darwin-aarch64;
                # A helper linking the store's zlib, and one needing macOS 15.
                faulty = pkgs.runCommandCC "release-inspect-faulty" { buildInputs = [ pkgs.zlib ]; } ''
                  mkdir -p $out/bin
                  printf '#include <zlib.h>\n#include <stdio.h>\nint main(void) { puts(zlibVersion()); return 0; }\n' > zlinked.c
                  cc -o $out/bin/zlinked zlinked.c -lz
                  printf 'int main(void) { return 0; }\n' > newer.c
                  cc -mmacosx-version-min=15.0 -o $out/bin/newer newer.c
                '';
              in
              pkgs.runCommand "release-inspect-desktop"
                {
                  __noChroot = true;
                  nativeBuildInputs = [
                    (lib.release.inspect { inherit pkgs; })
                    pkgs.cctools
                  ];
                }
                ''
                  export HOME=$TMPDIR
                  mkdir apple
                  ln -s /usr/bin/codesign /usr/bin/plutil apple/
                  export PATH=$PATH:$PWD/apple
                  app="Forge Café Demo.app"

                  # A writable copy of the bundle, as the release job makes.
                  copy() {
                    mkdir "$1"
                    cp -R ${bundle}/. "$1"/
                    chmod -R u+w "$1"
                  }
                  seal() {
                    codesign --force --sign - --timestamp=none "$1/$app"
                  }
                  # The prefix `$1` fails with `$2` as its one problem.
                  refused() {
                    if forge-release-inspect darwin-aarch64 "$1" app desktop 2> "$1.log"; then
                      echo "the $1 prefix passed" >&2
                      exit 1
                    fi
                    printf 'app: the darwin-aarch64 prefix cannot be released:\n  %s\n' "$2" > "$1.expected"
                    diff "$1.expected" "$1.log" >&2 || { echo "the $1 prefix failed otherwise" >&2; exit 1; }
                  }

                  copy good
                  seal good
                  forge-release-inspect darwin-aarch64 good app desktop

                  copy entry
                  echo readme > entry/README.txt
                  seal entry
                  refused entry ".: holds $app, README.txt; a desktop app's prefix holds one entry, its <Title>.app bundle"

                  copy key
                  plutil -remove CFBundleDisplayName "key/$app/Contents/Info.plist"
                  seal key
                  refused key "$app/Contents/Info.plist: has no CFBundleDisplayName"

                  copy store
                  cp ${faulty}/bin/zlinked "store/$app/Contents/Helpers/zlinked"
                  seal store
                  library=$(otool -L ${faulty}/bin/zlinked | awk 'NR > 1 && /\/nix\/store\// { print $1 }')
                  refused store "$app/Contents/Helpers/zlinked: links a library outside macOS and the bundle: $library"

                  copy libexec
                  mkdir "libexec/$app/Contents/libexec"
                  cp "libexec/$app/Contents/Helpers/cli" "libexec/$app/Contents/libexec/cli"
                  seal libexec
                  refused libexec "$app/Contents/libexec/cli: is Mach-O code outside Contents/MacOS/, Contents/Helpers/ and Contents/Frameworks/"

                  copy executable
                  cp "executable/$app/Contents/Helpers/cli" "executable/$app/Contents/MacOS/cli"
                  seal executable
                  refused executable "$app/Contents/MacOS/cli: is in Contents/MacOS/, which holds the app's executable alone; a helper tool goes flat in Contents/Helpers/"

                  copy seal
                  seal seal
                  printf x >> "seal/$app/Contents/Resources/AppIcon.icns"
                  refused seal "$app: is not validly sealed (codesign --verify --deep --strict): $app: a sealed resource is missing or invalid"

                  copy minos
                  cp ${faulty}/bin/newer "minos/$app/Contents/Helpers/newer"
                  seal minos
                  refused minos "$app/Contents/Helpers/newer: needs macOS 15.0, newer than LSMinimumSystemVersion ${pkgs.stdenv.hostPlatform.darwinMinVersion}"

                  forge-release-inspect darwin-aarch64 ${desktopCli.release.targets.darwin-aarch64} cli cli
                  status=0
                  forge-release-inspect windows-x86_64 good app desktop 2> windows.log || status=$?
                  [ "$status" = 2 ] && grep -qxF 'app: forge releases a desktop app for darwin-aarch64 and linux-x86_64 only, not windows-x86_64' windows.log \
                    || { echo "a desktop app for windows-x86_64 exited $status:" >&2; cat windows.log >&2; exit 1; }
                  touch $out
                '';
          }
          // pkgs.lib.optionalAttrs (system == "x86_64-linux") {
            # The app's Linux `package`, built in Nix: the prefix with the
            # binary, which runs, has a run path to the libraries the window
            # opens by name, and comes with the launcher entry and the icon.
            rust-desktop-linux =
              pkgs.runCommand "rust-desktop-linux" { nativeBuildInputs = [ pkgs.patchelf ]; }
                ''
                  cd ${desktopApp.package}
                  [ "$(./bin/app)" = "hello from app" ] || { echo "bin/app does not run" >&2; exit 1; }
                  runpath=$(patchelf --print-rpath bin/app)
                  case ":$runpath:" in
                    *:${desktopWorkspace.window.runEnvironment.LD_LIBRARY_PATH}:*) ;;
                    *) echo "bin/app's run path is $runpath" >&2; exit 1 ;;
                  esac
                  [ -f share/applications/app.desktop ] || { echo "no launcher entry" >&2; exit 1; }
                  [ -f share/icons/hicolor/512x512/apps/app.png ] || { echo "no icon" >&2; exit 1; }
                  [ -x libexec/app/helper ] || { echo "libexec/app/helper is not executable" >&2; exit 1; }
                  touch $out
                '';

            # The Linux release target as the release job finishes it: the
            # skeleton copied and made writable, then the binary placed at
            # `bin/app`, which gives the documented layout. The binary stands
            # in for the one the job builds outside Nix: the app's Nix build
            # linked with an empty run path (removing a full one leaves its
            # text in the binary), its empty `RUNPATH` entry removed, given
            # the system's interpreter. The inspector
            # passes it with the target's glibc floor and `NEEDED` list, and
            # each fault fails it with its own one problem: the store's
            # interpreter, a run path, a `GLIBC_2.38` reference, an unlisted
            # `NEEDED` library, a store path left in the binary, a missing
            # icon, and a dynamic executable elsewhere in the prefix (every
            # other ELF file stays static). The Linux arguments are required.
            release-inspect-linux-desktop =
              let
                skeleton = desktopApp.release.targets.linux-x86_64;
                inherit (skeleton) native;
                standIn = desktopApp.package.binary.overrideAttrs {
                  postFixup = "";
                  NIX_DONT_SET_RPATH = "1";
                };
              in
              pkgs.runCommandCC "release-inspect-linux-desktop"
                {
                  nativeBuildInputs = [
                    (lib.release.inspect { inherit pkgs; })
                    pkgs.patchelf
                  ];
                  # The GLIBC_2.38 fault is compiled without fortification,
                  # which would swap in a checked variant.
                  hardeningDisable = [ "fortify" ];
                }
                ''
                  needed=${pkgs.lib.escapeShellArg (builtins.concatStringsSep " " native.needed)}
                  inspect() {
                    forge-release-inspect linux-x86_64 "$1" app desktop ${native.glibc} "$needed"
                  }
                  # The release job's merge: a writable copy of the skeleton,
                  # with `$2` placed at `bin/app`.
                  merge() {
                    mkdir "$1"
                    cp -R ${skeleton}/. "$1"/
                    chmod -R u+w "$1"
                    [ ! -e "$1/bin/app" ] || { echo "the skeleton holds bin/app" >&2; exit 1; }
                    mkdir -p "$1/bin"
                    cp "$2" "$1/bin/app"
                  }
                  # The prefix `$1` fails with the rest of the arguments as
                  # its problems.
                  refused() {
                    local name=$1
                    shift
                    if inspect "$name" 2> "$name.log"; then
                      echo "the $name prefix passed" >&2
                      exit 1
                    fi
                    { echo "app: the linux-x86_64 prefix cannot be released:"; printf '  %s\n' "$@"; } > "$name.expected"
                    diff "$name.expected" "$name.log" >&2 || { echo "the $name prefix failed otherwise" >&2; exit 1; }
                  }

                  cp ${standIn}/bin/app standin
                  chmod u+w standin
                  [ -z "$(patchelf --print-rpath standin)" ] || { echo "the stand-in has a run path" >&2; exit 1; }
                  patchelf --set-interpreter /lib64/ld-linux-x86-64.so.2 --remove-rpath standin

                  merge good standin
                  layout=$(cd good && find . | LC_ALL=C sort | tr '\n' ' ')
                  expected=". ./bin ./bin/app ./libexec ./libexec/app ./libexec/app/helper ./share ./share/app ./share/app/data.txt ./share/app/link.txt ./share/applications ./share/applications/app.desktop ./share/icons ./share/icons/hicolor ./share/icons/hicolor/512x512 ./share/icons/hicolor/512x512/apps ./share/icons/hicolor/512x512/apps/app.png "
                  [ "$layout" = "$expected" ] || { echo "the merged prefix holds: $layout" >&2; exit 1; }
                  inspect good

                  merge interpreter standin
                  patchelf --set-interpreter ${pkgs.stdenv.cc.bintools.dynamicLinker} interpreter/bin/app
                  refused interpreter "bin/app: has the program interpreter ${pkgs.stdenv.cc.bintools.dynamicLinker}, not /lib64/ld-linux-x86-64.so.2"

                  merge runpath standin
                  patchelf --set-rpath /opt/app/lib runpath/bin/app
                  refused runpath "bin/app: has a run path (RUNPATH /opt/app/lib); its libraries come from the system's own"

                  printf '#include <stdio.h>\n#include <string.h>\nint main(int argc, char **argv) { char copy[8]; strlcpy(copy, argv[0], sizeof copy); puts(copy); return argc - 1; }\n' > newer.c
                  # Linked with no run path: stdenv's `-rpath $out/lib` (in
                  # NIX_LDFLAGS) dropped, and none added for the libraries,
                  # which the C wrapper reads salted with the target.
                  salt=${builtins.replaceStrings [ "-" ] [ "_" ] pkgs.stdenv.hostPlatform.config}
                  (
                    unset NIX_LDFLAGS "NIX_LDFLAGS_$salt"
                    export "NIX_DONT_SET_RPATH_$salt=1"
                    cc -O0 -o newer newer.c
                  )
                  [ -z "$(patchelf --print-rpath newer)" ] || { echo "the GLIBC_2.38 fault has a run path: $(patchelf --print-rpath newer)" >&2; exit 1; }
                  patchelf --set-interpreter /lib64/ld-linux-x86-64.so.2 --remove-rpath newer
                  merge glibc newer
                  refused glibc "bin/app: needs GLIBC_2.38, newer than the glibc floor ${native.glibc}"

                  merge unlisted standin
                  patchelf --add-needed libz.so.1 unlisted/bin/app
                  refused unlisted "bin/app: needs libz.so.1, which is not one of the libraries it may need: $needed"

                  merge stored standin
                  leaked=/nix/store/00000000000000000000000000000000-vendor-cargo-deps/arrayvec-0.7.6/src/arrayvec.rs
                  printf '\0%s\0' "$leaked" >> stored/bin/app
                  refused stored "bin/app: names /nix/store in 1 string(s), the first: $leaked"

                  merge icon standin
                  rm icon/share/icons/hicolor/512x512/apps/app.png
                  refused icon "share/icons/hicolor/512x512/apps/app.png: is missing; a desktop app's prefix holds its launcher entry and its icon"

                  merge helper standin
                  cp standin helper/libexec/app/tool
                  refused helper "libexec/app/tool: has a program interpreter (/lib64/ld-linux-x86-64.so.2); a Linux executable must be static"

                  status=0
                  forge-release-inspect linux-x86_64 good app desktop 2> arguments.log || status=$?
                  [ "$status" = 2 ] && grep -qF 'usage:' arguments.log \
                    || { echo "a Linux desktop app without its floor and libraries exited $status:" >&2; cat arguments.log >&2; exit 1; }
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
