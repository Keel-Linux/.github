"""A web application of one login form, for the webshot.py test.

usage: python3 loginsrv.py PORT

/ is the login form (fields #u and #p, button #go); a POST of admin and
s3cret sets a cookie and goes to /admin, which says Dashboard with the
cookie and denied, with 403, without it. /challenge is a page that goes to / after
two seconds, as the challenge of Anubis does once it is solved. /late has
the form in the page but hidden, and blocks its submit, until a script shows
it after five seconds, as the login page of Odoo 18 does until its lazy
script has loaded; /never is the same page, and its form never shows.
/themed has a stylesheet that loads and two that the page turns off, one
with the disabled attribute and one from its script, as the theme switch of
mdBook does; /broken has a stylesheet link that answers a page of HTML.
"""

import http.server
import sys
import urllib.parse

FORM = ('<h1>Login</h1><form method=post><input id=u name=u>'
        '<input id=p name=p type=password><button id=go>Go</button></form>')

HIDDEN = ('<h1>Login</h1><form id=f method=post action=/ style="display:none">'
          '<input id=u name=u><input id=p name=p type=password>'
          '<button id=go>Go</button></form>'
          '<script>var f = document.getElementById("f");'
          'function block(e) { e.preventDefault(); e.stopImmediatePropagation(); }'
          'f.addEventListener("submit", block, true);%s</script>')
THEMED = ('<link rel=stylesheet href=/main.css>'
          '<link rel=stylesheet id=dark href=/dark.css disabled>'
          '<link rel=stylesheet id=light href=/light.css>'
          '<script>document.getElementById("light").disabled = true;</script>'
          '<h1>Themed</h1>')
BROKEN = '<link rel=stylesheet href=/main.css><link rel=stylesheet href=/page.css><h1>Broken</h1>'
SHOW = ('setTimeout(function() { f.removeEventListener("submit", block, true);'
        ' f.style.display = ""; }, 5000);')


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def page(self, body, code=200, extra=None):
        self.send_response(code)
        self.send_header("Content-Type", "text/html")
        for key, value in (extra or {}).items():
            self.send_header(key, value)
        self.end_headers()
        self.wfile.write(body.encode())

    def do_GET(self):
        if "HeadlessChrome" in (self.headers.get("User-Agent") or ""):
            # as Anubis does: a browser that names itself headless is denied
            self.page("<h1>Access Denied</h1>", 403)
        elif self.path.endswith(".css") and not self.path.startswith("/page"):
            self.send_response(200)
            self.send_header("Content-Type", "text/css")
            self.end_headers()
            self.wfile.write(b"h1 { color: #123456 }")
        elif self.path.startswith("/themed"):
            self.page(THEMED)
        elif self.path.startswith("/broken"):
            self.page(BROKEN)
        elif self.path.startswith("/challenge"):
            self.page("<p>Making sure you are not a bot</p>"
                      "<script>setTimeout(function(){location='/'}, 2000)</script>")
        elif self.path.startswith("/late"):
            self.page(HIDDEN % SHOW)
        elif self.path.startswith("/never"):
            self.page(HIDDEN % "")
        elif self.path.startswith("/admin"):
            good = "kc=ok" in (self.headers.get("Cookie") or "")
            self.page("<h1>%s</h1>" % ("Dashboard" if good else "denied"), 200 if good else 403)
        else:
            self.page(FORM)

    def do_POST(self):
        size = int(self.headers["Content-Length"])
        form = urllib.parse.parse_qs(self.rfile.read(size).decode())
        good = form.get("u") == ["admin"] and form.get("p") == ["s3cret"]
        if self.path.startswith("/stay"):
            # a login that fails and shows its form again
            self.page(FORM)
            return
        self.page("", 302, {"Location": "/admin",
                            "Set-Cookie": "kc=%s; Path=/" % ("ok" if good else "no")})


http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
