#!/bin/sh
# su and sudo history - root only. Command arguments after a password option
# are redacted by the analysis before anything leaves the controller.
echo "@@SECTION su"
tail -n 60 /var/adm/sulog 2>/dev/null
echo "@@SECTION sudo"
for f in /var/adm/sudo.log /var/log/sudo.log /var/adm/syslog /var/log/secure /var/log/auth.log; do
    [ -r "$f" ] && grep -E 'sudo|su:' "$f" | tail -n 60
done
exit 0
