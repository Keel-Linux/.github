# shellcheck shell=bash
# The test relay of the operator journey (decision 0109), set up on a
# fresh Debian 13 machine as root. keel-commission-relay sends this script
# on the standard input of KC_RELAY, after the lines that set RELAY_USER,
# RELAY_PASSWORD, RELAY_SENDER and RELAY_DOMAIN. It prints "host<TAB>ADDRESS"
# and one "pass|fail<TAB>CHECK<TAB>DETAIL" line for each check of the self
# test, and never the password.
#
#   port 587: submission, STARTTLS required, then SASL (Dovecot, a password
#             file, no mailbox)
#   port 465: the same with TLS from the start (wrapper mode)
#   both:     only RELAY_USER logs in, it may send only as RELAY_SENDER
#             (smtpd_sender_login_maps, reject_sender_login_mismatch; the
#             null sender is refused), and only to RELAY_DOMAIN; port 25
#             takes mail from the machine only
#   delivery: every address of RELAY_DOMAIN goes to the maildir of the user
#             journey, /var/lib/journey-relay/Maildir, with the address in
#             X-Original-To; nothing leaves the machine
#   TLS:      the snakeoil certificate of ssl-cert
set -eu
umask 022
export DEBIAN_FRONTEND=noninteractive
home=/var/lib/journey-relay
echo "postfix postfix/main_mailer_type select Internet Site" | debconf-set-selections
echo "postfix postfix/mailname string relay.test" | debconf-set-selections
apt-get -q update > /dev/null
apt-get -q -y install postfix dovecot-core ssl-cert python3 > /dev/null
make-ssl-cert generate-default-snakeoil --force-overwrite
id journey > /dev/null 2>&1 || useradd --system --home-dir "$home" --shell /usr/sbin/nologin journey
install -d -o journey -g journey -m 0700 "$home"

# Dovecot: SASL for Postfix, one user, nothing else
( umask 077; printf '%s:{PLAIN}%s\n' "$RELAY_USER" "$RELAY_PASSWORD" > /etc/dovecot/journey.passwd )
chgrp dovecot /etc/dovecot/journey.passwd
chmod 0640 /etc/dovecot/journey.passwd
[ -e /etc/dovecot/dovecot.conf.dist ] || cp /etc/dovecot/dovecot.conf /etc/dovecot/dovecot.conf.dist
case "$(dovecot --version)" in
    2.3*)
        cat > /etc/dovecot/dovecot.conf <<CONF
protocols =
ssl = no
auth_mechanisms = plain login
passdb {
  driver = passwd-file
  args = /etc/dovecot/journey.passwd
}
userdb {
  driver = static
  args = uid=journey gid=journey home=$home
}
service auth {
  unix_listener /var/spool/postfix/private/auth {
    mode = 0660
    user = postfix
    group = postfix
  }
}
CONF
        ;;
    *)
        cat > /etc/dovecot/dovecot.conf <<CONF
dovecot_config_version = 2.4.0
dovecot_storage_version = 2.4.0
protocols =
ssl = no
auth_mechanisms = plain login
passdb passwd-file {
  passwd_file_path = /etc/dovecot/journey.passwd
}
userdb static {
  fields {
    uid = journey
    gid = journey
    home = $home
  }
}
service auth {
  unix_listener /var/spool/postfix/private/auth {
    mode = 0660
    user = postfix
    group = postfix
  }
}
CONF
        ;;
esac

# Postfix
printf '%s %s\n' "$RELAY_SENDER" "$RELAY_USER" > /etc/postfix/journey_senders
postmap /etc/postfix/journey_senders
printf '<> REJECT the null sender is not the sender of this login\n' > /etc/postfix/journey_null_sender
postmap /etc/postfix/journey_null_sender
postconf -e "mydestination = $RELAY_DOMAIN, localhost" "local_recipient_maps =" \
    "luser_relay = journey@localhost" "home_mailbox = Maildir/" "inet_interfaces = all" "inet_protocols = all" \
    "mynetworks = 127.0.0.0/8 [::1]/128" "smtpd_client_restrictions = permit_mynetworks, reject" \
    "smtpd_relay_restrictions = permit_mynetworks, reject_unauth_destination" \
    "default_transport = error:the test relay delivers only to $RELAY_DOMAIN" \
    "relay_transport = error:the test relay delivers only to $RELAY_DOMAIN" \
    "smtpd_tls_cert_file = /etc/ssl/certs/ssl-cert-snakeoil.pem" \
    "smtpd_tls_key_file = /etc/ssl/private/ssl-cert-snakeoil.key" \
    "smtpd_sasl_type = dovecot" "smtpd_sasl_path = private/auth" \
    "smtpd_sender_login_maps = hash:/etc/postfix/journey_senders" \
    "smtpd_null_access_lookup_key = <>"
for service in submission smtps; do
    postconf -M "$service/inet=$service inet n - y - - smtpd"
    postconf -P "$service/inet/syslog_name=postfix/$service" \
        "$service/inet/smtpd_tls_security_level=encrypt" \
        "$service/inet/smtpd_sasl_auth_enable=yes" \
        "$service/inet/smtpd_tls_auth_only=yes" \
        "$service/inet/smtpd_client_restrictions=permit_sasl_authenticated,reject" \
        "$service/inet/smtpd_sender_restrictions=reject_sender_login_mismatch,check_sender_access,hash:/etc/postfix/journey_null_sender" \
        "$service/inet/smtpd_relay_restrictions=permit_sasl_authenticated,reject" \
        "$service/inet/smtpd_recipient_restrictions=reject_unauth_destination"
done
postconf -P "smtps/inet/smtpd_tls_wrappermode=yes"
systemctl restart dovecot postfix
sleep 2

printf 'host\t%s\n' "$(ip -6 -o addr show scope global | awk '{ split($4, a, "/"); print a[1]; exit }')"

# the self test: the allowed login and sender pass on 587 and 465; another
# sender, no login, a wrong password and another domain are refused
RELAY_USER="$RELAY_USER" RELAY_PASSWORD="$RELAY_PASSWORD" RELAY_SENDER="$RELAY_SENDER" \
    RELAY_DOMAIN="$RELAY_DOMAIN" python3 -I - <<'PY'
import os, smtplib, ssl, time
user, password = os.environ["RELAY_USER"], os.environ["RELAY_PASSWORD"]
sender, domain = os.environ["RELAY_SENDER"], os.environ["RELAY_DOMAIN"]
ctx = ssl._create_unverified_context()
stamp = str(int(time.time()))


def connect(port):
    if port == 465:
        return smtplib.SMTP_SSL("127.0.0.1", 465, context=ctx, timeout=30)
    s = smtplib.SMTP("127.0.0.1", 587, timeout=30)
    s.starttls(context=ctx)
    return s


def send(port, login, mail_from, rcpt, pw=None):
    """The SMTP code of the first refusal, or 250"""
    try:
        s = connect(port)
        if login:
            s.login(user, pw or password)
        code, _ = s.mail(mail_from)
        if code >= 400:
            return code
        code, _ = s.rcpt(rcpt)
        if code >= 400:
            return code
        code, _ = s.data(f"From: {mail_from}\r\nTo: {rcpt}\r\nSubject: self test\r\n\r\nself test\r\n")
        s.quit()
        return code
    except smtplib.SMTPAuthenticationError as e:
        return e.smtp_code
    except smtplib.SMTPException as e:
        return getattr(e, "smtp_code", 599)


def line(ok, name, detail):
    print(f"{'pass' if ok else 'fail'}\tselftest.{name}\t{detail}", flush=True)


for port in (587, 465):
    rcpt = f"selftest-{port}-{stamp}@{domain}"
    got = send(port, True, sender, rcpt)
    line(got == 250, f"{port}.allowed", f"the allowed sender: {got}")
    got = send(port, True, f"other@{sender.split('@')[1]}", f"x-{stamp}@{domain}")
    line(got >= 500, f"{port}.other-sender", f"another sender: {got}")
    got = send(port, True, "", f"x-{stamp}@{domain}")
    line(got >= 500, f"{port}.null-sender", f"the null sender: {got}")
    got = send(port, True, sender, f"x-{stamp}@example.org")
    line(got >= 500, f"{port}.other-domain", f"a recipient of another domain: {got}")
    got = send(port, True, sender, f"x-{stamp}@{domain}", pw=password + "x")
    line(got >= 500, f"{port}.bad-password", f"a wrong password: {got}")
    got = send(port, False, sender, f"x-{stamp}@{domain}")
    line(got >= 500, f"{port}.no-login", f"no login: {got}")
    found = ""
    for _ in range(30):
        for sub in ("new", "cur"):
            folder = f"/var/lib/journey-relay/Maildir/{sub}"
            for name in os.listdir(folder) if os.path.isdir(folder) else []:
                with open(os.path.join(folder, name), errors="replace") as f:
                    if f"X-Original-To: {rcpt}\n" in f.read():
                        found = name
        if found:
            break
        time.sleep(1)
    line(bool(found), f"{port}.delivered", f"the mail to {rcpt} is in the maildir" if found else f"no mail to {rcpt}")
PY
