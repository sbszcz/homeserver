#!/usr/bin/env bash
# {{ ansible_managed }}
# Kopia-Backup fuer Job "{{ backup_job.name }}": NAS abwarten, Platten wecken,
# Daten vorbereiten, Snapshot erstellen. Ausgabe landet im Journal der Unit
# kopia-backup@{{ backup_job.name }}.service.
set -euo pipefail

log() { echo "[{{ backup_job.name }}] $*"; }

# Dauer der Phasen fuer das Monitoring (plan/monitoring.md, Inkrement 2). Wird nur
# nach einem erfolgreichen Lauf geschrieben; Fehler dabei brechen das Backup nicht ab.
metrics_dir="{{ kopia_metrics_dir }}"
metrics_unit="kopia-backup@{{ backup_job.name }}.service"
phase_names=()
phase_seconds=()
phase_t0=0
phase_start() { phase_t0="$(date +%s)"; }
phase_end() { phase_names+=("$1"); phase_seconds+=("$(( $(date +%s) - phase_t0 ))"); }

write_phase_metrics() {
  [ -d "$metrics_dir" ] || return 0
  local target="$metrics_dir/kopia-backup-{{ backup_job.name }}-phases.prom" tmp i
  tmp="$(mktemp "$metrics_dir/.kopia-backup-{{ backup_job.name }}-phases.XXXXXX")" || return 1
  if {
    echo "# HELP kopia_job_phase_duration_seconds Dauer der Phasen des letzten erfolgreichen Laufs."
    echo "# TYPE kopia_job_phase_duration_seconds gauge"
    for i in "${!phase_names[@]}"; do
      echo "kopia_job_phase_duration_seconds{unit=\"${metrics_unit}\",phase=\"${phase_names[$i]}\"} ${phase_seconds[$i]}"
    done
  } > "$tmp" && chmod 0644 "$tmp" && mv -f "$tmp" "$target"; then
    return 0
  fi
  rm -f "$tmp"
  return 1
}

{% if backup_job.wake_path is defined %}
log "Warte auf NAS {{ kopia_nas_host }} (max. {{ kopia_nas_wait_seconds }} s) ..."
phase_start
deadline=$(( $(date +%s) + {{ kopia_nas_wait_seconds }} ))
until rpcinfo -T tcp {{ kopia_nas_host }} nfs > /dev/null 2>&1; do
  if [ "$(date +%s)" -ge "$deadline" ]; then
    log "FEHLER: NAS {{ kopia_nas_host }} ist nach {{ kopia_nas_wait_seconds }} s nicht erreichbar"
    exit 1
  fi
  sleep 30
done
phase_end nas_wait
log "NAS erreichbar"

# Der Zugriff loest das Automount aus und weckt die Platten aus dem Ruhezustand.
# Der Mount ist "hard"; SIGKILL beendet einen haengenden Zugriff trotzdem.
log "Wecke Platten ueber {{ backup_job.wake_path }} (max. {{ kopia_nas_wake_seconds }} s) ..."
phase_start
timeout -s KILL {{ kopia_nas_wake_seconds }} ls "{{ backup_job.wake_path }}" > /dev/null
phase_end wake
log "Platten bereit"
{% endif %}

log "Vorbereitung in {{ backup_job.container }} (max. {{ backup_job.timeout }} s) ..."
phase_start
docker exec {{ backup_job.container }} timeout -k 10 {{ backup_job.timeout }} {{ backup_job.command }}
phase_end prepare
log "Vorbereitung abgeschlossen"

log "Snapshot von {{ backup_job.source }} ..."
phase_start
docker exec kopia kopia snapshot create "{{ backup_job.source }}"
phase_end snapshot
log "Backup erfolgreich"

write_phase_metrics || log "WARNUNG: Phasen-Metriken konnten nicht geschrieben werden"
