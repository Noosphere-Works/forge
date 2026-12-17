# A stand-in upstream for the image-forward check: answers every request
# with what it received (method, path, each header field as sent, body) as
# JSON, and with the fields a sign-in answer carries. A path under
# /v1/redirect answers 303.
import json
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer


class Echo(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def answer(self):
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length).decode() if length else ""
        received = {
            "method": self.command,
            "path": self.path,
            "headers": [[name.lower(), value] for name, value in self.headers.items()],
            "body": body,
        }
        out = json.dumps(received).encode()

        if self.path.startswith("/v1/redirect"):
            self.send_response(303)
            self.send_header("Location", "https://github.com/login/oauth/authorize?state=a%2Fb")
        else:
            self.send_response(200)
        self.send_header("Set-Cookie", "__Host-magos_session=s1; Path=/; Secure; HttpOnly; SameSite=Lax")
        self.send_header("Set-Cookie", "magos_state=s2; Path=/v1/; Secure; HttpOnly")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Retry-After", "7")
        self.send_header("magos-api", "3")
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(out)))
        self.end_headers()
        self.wfile.write(out)

    do_GET = do_POST = do_PUT = do_DELETE = answer

    def log_message(self, *_):
        pass


HTTPServer(("127.0.0.1", int(sys.argv[1])), Echo).serve_forever()
