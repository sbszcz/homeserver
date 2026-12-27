#!/usr/bin/env bash
# {{ ansible_managed }}
# Schreibt Metriken zum letzten Lauf einer Kopia-Unit in das Textfile-Verzeichnis
# des node_exporter. Aufruf aus der Unit:
#   ExecStopPost=-/usr/local/bin/kopia-job-metrics %n
# systemd setzt dabei SERVICE_RESULT ("success", "exit-code", "timeout", ...).
#
# Dateien (Name aus der Unit, z. B. kopia-backup@paperless.service -> kopia-backup-paperless):
#   <name>.prom          Ende, Ergebnis und Dauer des letzten Laufs (immer)
#   <name>-success.prom  Ende des letzten erfolgreichen Laufs (nur bei Erfolg), damit
#                        dieser Wert einen Fehlschlag ueberlebt
#
# Darf das Backup nie beeinflussen: endet immer mit Exit 0. Ausgaben nur bei
# Problemen, weil kopia-notify das Log dieses Laufs in die Fehlermeldung uebernimmt.
set -u

unit="${1:-}"
dir="{{ kopia_metrics_dir }}"

if [ -z "$unit" ] || [ ! -d "$dir" ]; then
  exit 0
fi

name="${unit%.service}"
name="${name//@/-}"
now="$(date +%s)"

if [ "${SERVICE_RESULT:-}" = "success" ]; then
  success=1
else
  success=0
fi

# Start des Hauptprozesses als Unix-Zeit ("@1766792400"); leer, falls unbekannt.
start="$(systemctl show -p ExecMainStartTimestamp --timestamp=unix --value "$unit" 2>/dev/null || true)"
start="${start#@}"

# Inhalt von stdin atomar nach $1 schreiben, damit node_exporter nie halbe Dateien liest.
write_prom() {
  local target="$1" tmp
  tmp="$(mktemp "$dir/.${name}.XXXXXX")" || return 1
  if cat > "$tmp" && chmod 0644 "$tmp" && mv -f "$tmp" "$target"; then
    return 0
  fi
  rm -f "$tmp"
  return 1
}

{
  echo "# HELP kopia_job_last_run_timestamp_seconds Ende des letzten Laufs der Unit (Unix-Zeit)."
  echo "# TYPE kopia_job_last_run_timestamp_seconds gauge"
  echo "kopia_job_last_run_timestamp_seconds{unit=\"${unit}\"} ${now}"
  echo "# HELP kopia_job_last_run_success 1, wenn der letzte Lauf der Unit erfolgreich war, sonst 0."
  echo "# TYPE kopia_job_last_run_success gauge"
  echo "kopia_job_last_run_success{unit=\"${unit}\"} ${success}"
  if [[ "$start" =~ ^[0-9]+$ ]] && [ "$start" -gt 0 ]; then
    echo "# HELP kopia_job_duration_seconds Dauer des letzten Laufs der Unit."
    echo "# TYPE kopia_job_duration_seconds gauge"
    echo "kopia_job_duration_seconds{unit=\"${unit}\"} $(( now - start ))"
  fi
} | write_prom "$dir/${name}.prom" \
  || echo "kopia-job-metrics: ${dir}/${name}.prom konnte nicht geschrieben werden"

if [ "$success" -eq 1 ]; then
  {
    echo "# HELP kopia_job_last_success_timestamp_seconds Ende des letzten erfolgreichen Laufs der Unit (Unix-Zeit)."
    echo "# TYPE kopia_job_last_success_timestamp_seconds gauge"
    echo "kopia_job_last_success_timestamp_seconds{unit=\"${unit}\"} ${now}"
  } | write_prom "$dir/${name}-success.prom" \
    || echo "kopia-job-metrics: ${dir}/${name}-success.prom konnte nicht geschrieben werden"
fi

exit 0
