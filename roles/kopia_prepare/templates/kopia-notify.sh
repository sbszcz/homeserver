#!/usr/bin/env bash
# {{ ansible_managed }}
# Meldet eine fehlgeschlagene Kopia-Unit an Apprise. Aufruf ueber
# kopia-notify@<unit>.service (OnFailure=kopia-notify@%n.service).
#
# Die Nachricht wird als Markdown gesendet. Ohne Format-Angabe uebernimmt Apprise
# den Text unveraendert in die HTML-Mail, dabei gehen die Zeilenumbrueche verloren.
# Log-Bloecke sind eingerueckt (Markdown-Codeblock), damit sie zeilengenau bleiben.
set -euo pipefail

unit="$1"
host="$(hostname)"

# Kurz warten, damit journald die letzten Zeilen der fehlgeschlagenen Unit sicher
# geschrieben hat.
sleep 2

prop() { systemctl show -p "$1" --value "$unit" 2>/dev/null || true; }
result="$(prop Result)"
exit_status="$(prop ExecMainStatus)"
started="$(prop ExecMainStartTimestamp)"
invocation="$(prop InvocationID)"

case "$unit" in
  kopia-backup@*) job="${unit#kopia-backup@}"; job="${job%.service}"; what="Backup \"${job}\"" ;;
  kopia-verify.service) what="Integritaetspruefung" ;;
  *) what="$unit" ;;
esac

# Nur die Ausgabe dieses Laufs, nicht die vorheriger Laeufe.
if [ -n "$invocation" ]; then
  run_log="$(journalctl --no-pager -o cat "_SYSTEMD_INVOCATION_ID=${invocation}" 2>&1 || true)"
else
  run_log="$(journalctl --no-pager -o cat -u "$unit" -n 30 2>&1 || true)"
fi

# Bekannte, harmlose Meldungen nicht in die Fehlermeldung uebernehmen.
noise='rclone storage provider is not actively tested|No passphrase was given'

# Container-IDs in den Meldungen um den Namen ergaenzen: "<name> (<id>)".
# Existiert der Container nicht mehr, bleibt die ID unveraendert.
for cid in $(printf '%s\n' "$run_log" | grep -oE '\b[0-9a-f]{64}\b' | sort -u || true); do
  cname="$(docker inspect --format '{% raw %}{{.Name}}{% endraw %}' "$cid" 2>/dev/null | sed 's#^/##' || true)"
  [ -n "$cname" ] || continue
  run_log="$(printf '%s\n' "$run_log" | sed "s/${cid}/${cname} (${cid})/g")"
done

# Letzter protokollierter Schritt des Backup-Skripts ("[job] ...") und alles danach.
last_step="$(printf '%s\n' "$run_log" | grep -E '^\[[^]]+\] ' | tail -n 1 | sed -E 's/^\[[^]]+\] //' || true)"
if [ -n "$last_step" ]; then
  error_lines="$(printf '%s\n' "$run_log" | awk '/^\[[^]]+\] / { buf = ""; next } { buf = buf $0 "\n" } END { printf "%s", buf }' | grep -vE "$noise" || true)"
else
  error_lines="$(printf '%s\n' "$run_log" | grep -vE "$noise" | tail -n 10 || true)"
fi
[ -n "$error_lines" ] || error_lines="(keine weitere Ausgabe)"

case "${result}:${exit_status}" in
  timeout:*) hint="Gesamtlaufzeit ueberschritten, systemd hat den Lauf abgebrochen (TimeoutStartSec)." ;;
  *:124) hint="Zeitlimit eines Schritts ueberschritten (z. B. timeout des Jobs in kopia_backup_jobs)." ;;
  *:137) hint="Prozess hart beendet (SIGKILL), z. B. Zeitlimit beim Wecken der NAS-Platten." ;;
  *) hint="" ;;
esac

indent() { sed 's/^/    /'; }

body="**Kopia: ${what} auf ${host} fehlgeschlagen**

- **Unit:** ${unit}
- **Start:** ${started:-unbekannt}
- **Ergebnis:** ${result:-unbekannt} (Exit-Status ${exit_status:-?})"
[ -z "$last_step" ] || body="${body}
- **Letzter Schritt:** ${last_step}"
[ -z "$hint" ] || body="${body}
- **Hinweis:** ${hint}"
body="${body}

**Fehlermeldung**

$(printf '%s\n' "$error_lines" | indent)

**Log dieses Laufs**

$(printf '%s\n' "$run_log" | indent)

Details auf ${host}: journalctl -u ${unit} --no-pager"

curl -fsS --max-time 30 \
  --data-urlencode "type=failure" \
  --data-urlencode "format=markdown" \
  --data-urlencode "title=[${host}] Kopia: ${what} fehlgeschlagen" \
  --data-urlencode "body=${body}" \
  "{{ kopia_apprise_url }}"
