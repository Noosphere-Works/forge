# The server of a static image that forwards path prefixes to other Fly apps:
# Caddy serves the site's files as static-web-server does for the kind, and
# passes every request under a forwarded prefix to its upstream over Fly's
# private network, not following redirects. `lib.image` uses it for a `web`
# or `bevy-web` piece whose `forward` is set; a piece without one keeps
# static-web-server.
#
#   pkgs           the nixpkgs Caddy and the config's tools come from
#   name           the piece, naming the config
#   root           the directory of the site's files
#   port           the port Caddy listens on
#   forward        `{ "<prefix>" = "<upstream>"; … }`: each prefix is `/`,
#                  one or more path segments, each followed by `/` (`/v1/`);
#                  each upstream is `http://<host>:<port>` (`http://magos.internal:3100`)
#   fallback       answer a path with no file with `index.html` (`web`)
#   immutable      mark `/assets/*` immutable for a year (`web`)
#   precompressed  serve the files' `.br` and `.gz` copies (`bevy-web`)
#
# The forward passes request and response headers as they arrive: `Origin`,
# `Sec-Fetch-*`, `Cookie`, `Authorization` and every other end-to-end header
# go through unchanged, each `Set-Cookie` stays its own field, a redirect
# reaches the browser with its `Location` as the upstream wrote it, and the
# site's own `Cache-Control` and compression never touch a forwarded answer.
# What Caddy adds as a proxy: `Via: 1.1 Caddy` on the request and the
# response, the peer's address appended to `X-Forwarded-For`, and
# `X-Forwarded-Host` when the request has none. Every peer is trusted, so
# the `X-Forwarded-Proto` Fly's proxy sets passes as it is. Hop-by-hop fields
# (`Connection` and those it names) end at each hop, as HTTP requires. The
# transport asks for no compression of its own, so an `Accept-Encoding`
# reaches the upstream only when the browser sent it.
{
  pkgs,
  name,
  root,
  port,
  forward,
  fallback,
  immutable,
  precompressed,
}:
let
  inherit (pkgs) lib;

  prefixPattern = "/([A-Za-z0-9._~-]+/)+";
  upstreamPattern = "http://[a-z0-9]([a-z0-9.-]*[a-z0-9])?:[0-9]{1,5}";
  prefixes = builtins.attrNames forward;
  nested = lib.filter (
    prefix: lib.any (other: other != prefix && lib.hasPrefix other prefix) prefixes
  ) prefixes;

  check =
    prefix:
    let
      upstream = forward.${prefix};
    in
    if builtins.match prefixPattern prefix == null then
      throw "forward: ${prefix} is not a path prefix like /v1/ (segments of letters, digits, . _ ~ and -, each followed by /)"
    else if !(builtins.isString upstream) || builtins.match upstreamPattern upstream == null then
      throw "forward: ${prefix} forwards to ${builtins.toJSON upstream}, not http://<host>:<port>"
    else
      prefix;

  checked =
    if prefixes == [ ] then
      throw "forward names no prefix"
    else if nested != [ ] then
      throw "forward: ${builtins.head nested} lies inside another forwarded prefix"
    else
      map check prefixes;

  route = prefix: ''
    handle ${prefix}* {
      reverse_proxy ${forward.${prefix}} {
        transport http {
          compression off
        }
      }
    }
  '';

  caddyfile = pkgs.writeText "${name}-Caddyfile" ''
    {
      admin off
      auto_https off
      persist_config off
      servers {
        trusted_proxies static 0.0.0.0/0 ::/0
      }
    }

    :${toString port} {
      ${lib.concatMapStrings route checked}
      handle /health {
        respond 200
      }

      handle {
        root * ${root}
        ${
          if immutable then
            ''
              @revalidated not path /assets/*
              header @revalidated Cache-Control "no-cache"
              header /assets/* Cache-Control "public, max-age=31536000, immutable"
            ''
          else
            ''
              header Cache-Control "no-cache"
            ''
        }
        encode zstd gzip
        ${lib.optionalString fallback "try_files {path} /index.html"}
        file_server {
          ${lib.optionalString precompressed "precompressed br gzip"}
        }
      }
    }
  '';
in
rec {
  # The Caddyfile adapted to Caddy's JSON and validated, so a config Caddy
  # refuses fails the build rather than the machine.
  config = pkgs.runCommand "${name}-caddy.json" { } ''
    export HOME="$TMPDIR" XDG_DATA_HOME="$TMPDIR" XDG_CONFIG_HOME="$TMPDIR"
    cp ${caddyfile} Caddyfile
    chmod u+w Caddyfile
    ${pkgs.caddy}/bin/caddy fmt --overwrite Caddyfile
    ${pkgs.caddy}/bin/caddy adapt --config Caddyfile --adapter caddyfile > "$out"
    ${pkgs.caddy}/bin/caddy validate --config "$out"
  '';

  entrypoint = [
    "${pkgs.caddy}/bin/caddy"
    "run"
    "--config"
    "${config}"
  ];

  # Caddy keeps its instance data under these; the image's /tmp is writable.
  env = [
    "HOME=/tmp"
    "XDG_DATA_HOME=/tmp"
    "XDG_CONFIG_HOME=/tmp"
  ];
}
