# The OCI image Fly runs for a piece: the piece's flake package for
# x86_64-linux, wrapped by `dockerTools.streamLayeredImage`. np's image
# recipe (`deploy/template/image.nix`) as a pure function; the caller reads
# the workflow's inputs and passes them.
#
#   flake  the project's flake at the released commit (`builtins.getFlake …`).
#          `image` reads only `flake.inputs.nixpkgs` and
#          `flake.packages.x86_64-linux.<name>`, so any attribute set of that
#          shape will do.
#   piece  the piece: a package of the flake for x86_64-linux
#   kind   "rust-backend", "typescript-backend", "web", "bevy-web" or
#          "gpui-web" (a gpui app's web build, its package's `web`)
#   port   the port the piece listens on
#   site   optional: the web package a backend serves from its own origin
#          (`null` or "" for none)
#   forward  optional: for `web`, `bevy-web` and `gpui-web`, the path prefixes forwarded
#          to other Fly apps, `{ "/v1/" = "http://magos.internal:3100"; }`
#          (`null` for none); see `forward.nix`
{
  flake,
  piece,
  kind,
  port,
  site ? null,
  forward ? null,
}:
let
  system = "x86_64-linux";
  pkgs = import flake.inputs.nixpkgs { inherit system; };
  packages = flake.packages.${system};
  packageOf = name: packages.${name} or (throw "the flake has no package ${name} for ${system}");
  # What a static image serves: the package, or a gpui app's web build.
  package =
    if kind == "gpui-web" then
      (packageOf piece).web or (throw " declares no web build ([package.metadata.np.web] limit)")
    else
      packageOf piece;
  portString = toString port;
  # The keys the piece reads, as np names them: `<PIECE>_PORT`.
  upper = pkgs.lib.toUpper piece;
  portKey = "${upper}_PORT";
  siteRootKey = "${upper}_SITE_ROOT";
  web = if site == null || site == "" then null else packageOf site;

  backend =
    entrypoint:
    pkgs.dockerTools.streamLayeredImage {
      name = piece;
      contents = [ pkgs.cacert ];
      extraCommands = ''
        mkdir -p tmp
        chmod 1777 tmp
      '';
      config = {
        Entrypoint = entrypoint;
        Env = [
          "${portKey}=${portString}"
          "SSL_CERT_FILE=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"
        ]
        ++ pkgs.lib.optional (web != null) "${siteRootKey}=${web}/client";
        ExposedPorts."${portString}/tcp" = { };
      };
    };

  # A web's package is its built site: `dist`, whose `client` holds the pages.
  serverConfig = pkgs.writeText "${piece}-static-web-server.toml" ''
    [general]
    host = "::"
    port = ${portString}
    root = "${package}/client"
    page-fallback = "${package}/client/index.html"
    health = true
    compression = true
    cache-control-headers = false

    # Later rules win: hashed assets are immutable, everything else revalidates.
    [[advanced.headers]]
    source = "**"
    headers = { Cache-Control = "no-cache" }

    [[advanced.headers]]
    source = "/assets/**"
    headers = { Cache-Control = "public, max-age=31536000, immutable" }
  '';

  # A Bevy app's package is its web build: `client` holds the page, the
  # glue, the wasm and `assets/`, with brotli and gzip copies of the glue
  # and the wasm. No page fallback, since Bevy's loader would parse the page
  # as a missing asset; no immutable `assets/`, since asset names stay the
  # same across releases. The precompressed copies are served to a browser
  # that accepts them.
  bevyConfig = pkgs.writeText "${piece}-static-web-server.toml" ''
    [general]
    host = "::"
    port = ${portString}
    root = "${package}/client"
    health = true
    compression = true
    compression-static = true
    cache-control-headers = false

    [[advanced.headers]]
    source = "**"
    headers = { Cache-Control = "no-cache" }
  '';

  # A gpui app's package is its web build: `client` holds the page, the glue,
  # the wasm and gpui-kit's icons under `assets/icons`, with brotli and gzip
  # copies of the glue and the wasm. The page is the fallback, so a
  # conversation's address (`/c/<id>`) loads it; nothing is immutable, since
  # the files keep their names across releases.
  gpuiConfig = pkgs.writeText "${piece}-static-web-server.toml" ''
    [general]
    host = "::"
    port = ${portString}
    root = "${package}/client"
    page-fallback = "${package}/client/index.html"
    health = true
    compression = true
    compression-static = true
    cache-control-headers = false

    [[advanced.headers]]
    source = "**"
    headers = { Cache-Control = "no-cache" }
  '';

  # static-web-server with `config`), or with a forward, Caddy serving the
  # same files the same way (`forward.nix`).
  static = config: server: if forward != null then forwarding server else plain config;

  plain =
    config:
    pkgs.dockerTools.streamLayeredImage {
      name = piece;
      config = {
        Entrypoint = [
          "${pkgs.static-web-server}/bin/static-web-server"
          "--config-file"
          "${config}"
        ];
        ExposedPorts."${portString}/tcp" = { };
      };
    };

  forwarding =
    server:
    let
      caddy = import ./forward.nix (
        server
        // {
          inherit pkgs forward;
          name = piece;
          root = "${package}/client";
          port = portString;
        }
      );
    in
    pkgs.dockerTools.streamLayeredImage {
      name = piece;
      extraCommands = ''
        mkdir -p tmp
        chmod 1777 tmp
      '';
      config = {
        Entrypoint = caddy.entrypoint;
        Env = caddy.env;
        ExposedPorts."${portString}/tcp" = { };
      };
    };
in
# A backend forwards in its own code.
assert
  forward == null
  || kind == "web"
  || kind == "bevy-web"
  || kind == "gpui-web"
  || throw "forward is for the web, bevy-web and gpui-web kinds, not ${kind}";
if kind == "rust-backend" then
  backend [ "${package}/bin/${piece}" ]
else if kind == "typescript-backend" then
  backend [
    "${pkgs.bun}/bin/bun"
    "${package}/index.js"
  ]
else if kind == "web" then
  static serverConfig {
    fallback = true;
    immutable = true;
    precompressed = false;
  }
else if kind == "bevy-web" then
  static bevyConfig {
    fallback = false;
    immutable = false;
    precompressed = true;
  }
else if kind == "gpui-web" then
  static gpuiConfig {
    fallback = true;
    immutable = false;
    precompressed = true;
  }
else
  throw "kind must be rust-backend, typescript-backend, web, bevy-web or gpui-web, not ${kind}"
