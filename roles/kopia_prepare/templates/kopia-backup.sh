#!/usr/bin/env bash
# {{ ansible_managed }}
# Kopia-Backup fuer Job "{{ backup_job.name }}": NAS abwarten, Platten wecken,
# Daten vorbereiten, Snapshot erstellen. Ausgabe landet im Journal der Unit
# kopia-backup@{{ backup_job.name }}.service.
set -euo pipefail

log() { echo "[{{ backup_job.name }}] $*"; }

{% if backup_job.wake_path is defined %}
log "Warte auf NAS {{ kopia_nas_host }} (max. {{ kopia_nas_wait_seconds }} s) ..."
deadline=$(( $(date +%s) + {{ kopia_nas_wait_seconds }} ))
until rpcinfo -T tcp {{ kopia_nas_host }} nfs > /dev/null 2>&1; do
  if [ "$(date +%s)" -ge "$deadline" ]; then
    log "FEHLER: NAS {{ kopia_nas_host }} ist nach {{ kopia_nas_wait_seconds }} s nicht erreichbar"
    exit 1
  fi
  sleep 30
done
log "NAS erreichbar"

# Der Zugriff loest das Automount aus und weckt die Platten aus dem Ruhezustand.
# Der Mount ist "hard"; SIGKILL beendet einen haengenden Zugriff trotzdem.
log "Wecke Platten ueber {{ backup_job.wake_path }} (max. {{ kopia_nas_wake_seconds }} s) ..."
timeout -s KILL {{ kopia_nas_wake_seconds }} ls "{{ backup_job.wake_path }}" > /dev/null
log "Platten bereit"
{% endif %}

log "Vorbereitung in {{ backup_job.container }} (max. {{ backup_job.timeout }} s) ..."
docker exec {{ backup_job.container }} timeout -k 10 {{ backup_job.timeout }} {{ backup_job.command }}
log "Vorbereitung abgeschlossen"

log "Snapshot von {{ backup_job.source }} ..."
docker exec kopia kopia snapshot create "{{ backup_job.source }}"
log "Backup erfolgreich"
