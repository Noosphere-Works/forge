# A gpui app's web build, which `lib.rust.desktop` gives as `web` when the
# crate's manifest declares `[package.metadata.np.web]`:
#
#   [package.metadata.np.web]
#   limit = 5000000   # bytes of the wasm module compressed with brotli at quality 11
#
# The crate's library is built for `wasm32-unknown-unknown` as a `cdylib`,
# released for size, bound by the `wasm-bindgen` CLI `Cargo.lock` locks,
# and set in the page beside the crate (`web/index.html`), with gpui-kit's
# icons and brotli and gzip copies of the module and its glue. The build
# reports the module's size raw, with gzip and with brotli, and fails when
# its brotli size exceeds `limit`. np reads the same key.
{
  workspace,
  recipe,
  crate,
  manifest,
  version,
}:
let
  inherit (workspace) pkgs;
  inherit (pkgs) lib;
  key = "`[package.metadata.np.web]` in ${manifest.path}";
  rule = "a positive whole number of bytes, the most the wasm module may weigh compressed with brotli at quality 11";

  # `limit`, which stops evaluation, naming the manifest, when the table
  # or its `limit` is wrong.
  limit =
    let
      declaration = manifest.toml.package.metadata.np.web;
      value =
        if builtins.isAttrs declaration then
          declaration.limit or null
        else
          throw "${recipe}: ${key} must be a table holding `limit`, ${rule}";
    in
    if value == null then
      throw "${recipe}: ${key} needs `limit`, ${rule}"
    else if !(builtins.isInt value && value > 0) then
      throw "${recipe}: `limit` in ${key} must be ${rule}"
    else
      value;

  # The crate's folder, read from the workspace's root rather than its
  # source, as the icon is, so a new page rebuilds only what holds it.
  crateFolder = "${workspace.crateDir}/${crate}";
  page =
    if builtins.pathExists (workspace.root + "/${crateFolder}/web/index.html") then
      workspace.root + "/${crateFolder}/web"
    else
      throw "${recipe}: ${crate} has no ${crateFolder}/web/index.html, the page that loads its web build";

  # The library's file name: `[lib] name`, else the package's name with
  # `-` as `_`, as cargo names it.
  libName = manifest.toml.lib.name or (builtins.replaceStrings [ "-" ] [ "_" ] crate);

  # gpui-kit's icons, which its web build fetches one by one from
  # `assets/icons/` beside the page: the `gpui-kit-assets` crate
  # `Cargo.lock` locks, fetched as the vendored crates are. None when the
  # lock holds no such crate.
  lockedAssets = builtins.filter (package: (package.name or null) == "gpui-kit-assets") (
    (builtins.fromTOML (builtins.readFile (workspace.root + "/Cargo.lock"))).package or [ ]
  );
  icons =
    if lockedAssets == [ ] then
      null
    else if builtins.length lockedAssets > 1 then
      throw "${recipe}: Cargo.lock locks several gpui-kit-assets versions (${
        builtins.concatStringsSep ", " (map (package: package.version) lockedAssets)
      }), so forge cannot tell whose icons ${crate}'s web build fetches"
    else
      "${workspace.craneLib.downloadCargoPackage (builtins.head lockedAssets)}/assets/icons";

  # The build: the library alone as a `cdylib`, on dependencies of its own
  # built the same way, at the smallest size (`opt-level = "z"`, fat LTO,
  # one codegen unit, `panic = "abort"`, no debug information, stripped),
  # with an 8 MiB stack for gpui's layout. The vendored crates are named
  # by `/cargo/vendor`, so no panic location names the store. Stable Rust
  # builds it when gpui-kit's `web-threads` feature is left out.
  #
  # The crates are vendored by the wasm crane, as `dependenciesOf`
  # vendors them for the dependency build: with another vendor folder
  # their paths would differ, and cargo would build every dependency again.
  vendor = workspace.wasm.craneLib.vendorCargoDeps { inherit (workspace) src; };
  cargoCommand = ''
    cargoWithProfile rustc --locked --package ${crate} --lib --crate-type cdylib -- -C link-arg=-zstack-size=8388608
  '';
  buildArgs = workspace.commonArgs // {
    CARGO_BUILD_TARGET = "wasm32-unknown-unknown";
    CARGO_BUILD_RUSTFLAGS = "--remap-path-prefix=${vendor}=/cargo/vendor";
    CARGO_PROFILE = "release";
    CARGO_PROFILE_RELEASE_OPT_LEVEL = "z";
    CARGO_PROFILE_RELEASE_LTO = "true";
    CARGO_PROFILE_RELEASE_CODEGEN_UNITS = "1";
    CARGO_PROFILE_RELEASE_PANIC = "abort";
    CARGO_PROFILE_RELEASE_DEBUG = "0";
    CARGO_PROFILE_RELEASE_STRIP = "true";
    cargoVendorDir = vendor;
    buildPhaseCargoCommand = cargoCommand;
  };
  wasm = workspace.wasm.craneLib.buildPackage (
    buildArgs
    // {
      pname = "${crate}-web";
      inherit version;
      cargoArtifacts = workspace.dependenciesOf workspace.wasm.craneLib buildArgs;
      doNotPostBuildInstallCargoBinaries = true;
      installPhaseCommand = ''
        mkdir -p $out
        cp target/wasm32-unknown-unknown/release/${libName}.wasm $out/${crate}.wasm
      '';
    }
  );

  # The module bound by `wasm-bindgen --target web`, measured: `size.json`
  # beside `client/` holds its bytes raw, with gzip (level 9) and with
  # brotli (quality 11), and the limit. Over the limit the build fails.
  # No `wasm-opt`: at `-Oz` it left a gpui module larger after brotli.
  bound =
    pkgs.runCommand "${crate}-web-wasm-${version}"
      {
        nativeBuildInputs = [
          workspace.wasmBindgen
          pkgs.brotli
        ];
      }
      ''
        mkdir -p $out/client
        wasm-bindgen --target web --no-typescript --out-name ${crate} --out-dir $out/client ${wasm}/${crate}.wasm
        module=$out/client/${crate}_bg.wasm
        raw=$(wc -c < "$module" | tr -d ' ')
        gzip=$(gzip -9 -n -c "$module" | wc -c | tr -d ' ')
        brotli=$(brotli -q 11 -c "$module" | wc -c | tr -d ' ')
        echo "${recipe}: ${crate}'s web module is $raw bytes, $gzip with gzip, $brotli with brotli (limit ${toString limit})" >&2
        printf '{"raw":%s,"gzip":%s,"brotli":%s,"limit":%s}\n' "$raw" "$gzip" "$brotli" ${toString limit} > $out/size.json
        if [ "$brotli" -gt ${toString limit} ]; then
          over=${lib.escapeShellArg "over the limit of ${toString limit} that ${key} declares"}
          echo "${recipe}: ${crate}'s web module is $brotli bytes with brotli at quality 11, $over" >&2
          exit 1
        fi
      '';
in
{
  inherit limit;

  # The site, `$out/client/`: the page, the glue, the module and any
  # `snippets/` the glue imports, gpui-kit's icons under `assets/icons/`,
  # and brotli (`.br`) and gzip (`.gz`) copies of the glue and the module,
  # for a server to send a browser that accepts them. `$out/size.json`
  # holds the module's sizes.
  bundle =
    pkgs.runCommand "${crate}-web-${version}"
      {
        nativeBuildInputs = [ pkgs.brotli ];
        passthru = {
          inherit version wasm;
        };
      }
      (
        ''
          for name in ${crate}.js ${crate}_bg.wasm snippets assets/icons; do
            if [ -e ${page}/"$name" ]; then
              echo "${recipe}: ${crateFolder}/web/$name is a path the web build writes" >&2
              exit 1
            fi
          done
          mkdir -p $out/client
          cp -RL ${page}/. $out/client/
          cp -R ${bound}/. $out/
          chmod -R u+w $out
        ''
        + lib.optionalString (icons != null) ''
          mkdir -p $out/client/assets/icons
          cp ${icons}/*.svg $out/client/assets/icons/
        ''
        + ''
          for file in $out/client/${crate}_bg.wasm $out/client/${crate}.js; do
            brotli -q 11 -k "$file"
            gzip -9 -n -k "$file"
          done
        ''
      );
}
