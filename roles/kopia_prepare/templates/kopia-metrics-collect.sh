#!/usr/bin/env bash
# {{ ansible_managed }}
# Sammelt Snapshot-, Repository- und Google-Drive-Werte fuer das Monitoring und
# schreibt sie in das Textfile-Verzeichnis des node_exporter. Laeuft stuendlich
# (kopia-metrics.timer) und nach jedem Backup. Beruehrt keine NFS-Pfade (NAS-Ruhe):
# Kopia und rclone arbeiten nur mit dem Repository in Google Drive.
#
# Dateien:
#   kopia-snapshots.prom  je Quelle: juengster Snapshot, Groesse, Dateien, Fehler, Anzahl
#   kopia-remote.prom     Repository-Groesse in Google Drive und Drive-Kontingent
#   kopia-collector.prom  Zeitpunkt dieses Laufs, Erfolg je Teil, Drive erreichbar
# Schlaegt ein Teil fehl, bleibt seine Datei mit den alten Werten stehen. Der Ausfall
# ist dann an kopia-collector.prom erkennbar.
set -uo pipefail

dir="{{ kopia_metrics_dir }}"
remote="{{ kopia_rclone_remote }}"
repo_path="{{ kopia_rclone_repo_path }}"

if [ ! -d "$dir" ]; then
  exit 0
fi

log() { echo "kopia-metrics: $*"; }

# Inhalt von stdin atomar nach $1 schreiben, damit node_exporter nie halbe Dateien liest.
write_prom() {
  local target="$1" tmp
  tmp="$(mktemp "$dir/.kopia-metrics.XXXXXX")" || return 1
  if cat > "$tmp" && chmod 0644 "$tmp" && mv -f "$tmp" "$target"; then
    return 0
  fi
  rm -f "$tmp"
  return 1
}

# Je Quelle der juengste Snapshot. Groesse und Dateien aus rootEntry.summ, weil
# stats.fileCount nur die neu hochgeladenen Dateien zaehlt. endTime hat
# Nanosekunden, die fromdateiso8601 nicht versteht.
read -r -d '' snapshots_jq <<'JQ' || true
def ts: sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601;
def metric(name; help; f):
  "# HELP \(name) \(help)",
  "# TYPE \(name) gauge",
  (.[] | "\(name){source=\"\(.source)\"} \(f)");
[ group_by(.source)[]
  | sort_by(.endTime)
  | { source: "\(.[-1].source.userName)@\(.[-1].source.host):\(.[-1].source.path)",
      last: .[-1],
      count: length } ]
| metric("kopia_snapshot_last_timestamp_seconds"; "Ende des juengsten Snapshots der Quelle (Unix-Zeit)."; .last.endTime | ts),
  metric("kopia_snapshot_size_bytes"; "Logische Groesse des juengsten Snapshots der Quelle."; .last.rootEntry.summ.size // .last.stats.totalSize),
  metric("kopia_snapshot_files"; "Anzahl Dateien im juengsten Snapshot der Quelle."; .last.rootEntry.summ.files // .last.stats.fileCount),
  metric("kopia_snapshot_errors"; "Fehler beim juengsten Snapshot der Quelle."; .last.stats.errorCount // 0),
  metric("kopia_snapshots"; "Anzahl Snapshots der Quelle im Repository."; .count)
JQ

read -r -d '' remote_jq <<'JQ' || true
def g(name; help; v):
  (v | select(. != null)) as $v
  | "# HELP \(name) \(help)",
    "# TYPE \(name) gauge",
    "\(name){remote=\"\($r)\"} \($v)";
g("kopia_repository_size_bytes"; "Belegter Platz des Kopia-Repositorys im Speicher."; $s.bytes),
g("kopia_repository_blobs"; "Anzahl Dateien (Blobs) des Kopia-Repositorys im Speicher."; $s.count),
g("rclone_remote_quota_total_bytes"; "Gesamtes Kontingent des Speichers."; $a.total),
g("rclone_remote_quota_used_bytes"; "Von Google Drive belegter Platz."; $a.used),
g("rclone_remote_quota_trashed_bytes"; "Platz im Papierkorb von Google Drive."; $a.trashed),
g("rclone_remote_quota_other_bytes"; "Von anderen Diensten (Gmail, Google Fotos) belegter Platz."; $a.other),
g("rclone_remote_quota_free_bytes"; "Freier Platz im Kontingent."; $a.free)
JQ

snapshots_ok=0
remote_ok=0
remote_up=0

# Kopia gibt vor dem JSON Warnungen aus (z. B. zum rclone-Provider); nur ab "[" lesen.
if snapshots_json="$(docker exec kopia kopia snapshot list --all --json 2>/dev/null | sed -n '/^\[/,$p')" \
  && [ -n "$snapshots_json" ] \
  && snapshots_prom="$(printf '%s\n' "$snapshots_json" | jq -r "$snapshots_jq")" \
  && printf '%s\n' "$snapshots_prom" | write_prom "$dir/kopia-snapshots.prom"; then
  snapshots_ok=1
else
  log "Snapshots konnten nicht ermittelt werden"
fi

if about_json="$(docker exec kopia rclone about "${remote}:" --json 2>/dev/null)" \
  && printf '%s\n' "$about_json" | jq -e 'has("total")' > /dev/null 2>&1; then
  remote_up=1
else
  log "${remote}: ist nicht erreichbar (rclone about)"
fi

if [ "$remote_up" -eq 1 ] \
  && size_json="$(docker exec kopia rclone size "${remote}:${repo_path}" --json 2>/dev/null)" \
  && remote_prom="$(jq -rn --argjson a "$about_json" --argjson s "$size_json" --arg r "$remote" "$remote_jq")" \
  && printf '%s\n' "$remote_prom" | write_prom "$dir/kopia-remote.prom"; then
  remote_ok=1
else
  log "Repository-Groesse bzw. Kontingent konnten nicht ermittelt werden"
fi

{
  echo "# HELP kopia_metrics_last_collect_timestamp_seconds Zeitpunkt des letzten Laufs von kopia-metrics-collect (Unix-Zeit)."
  echo "# TYPE kopia_metrics_last_collect_timestamp_seconds gauge"
  echo "kopia_metrics_last_collect_timestamp_seconds $(date +%s)"
  echo "# HELP kopia_metrics_collect_success 1, wenn der Teil beim letzten Lauf ermittelt wurde, sonst 0."
  echo "# TYPE kopia_metrics_collect_success gauge"
  echo "kopia_metrics_collect_success{part=\"snapshots\"} ${snapshots_ok}"
  echo "kopia_metrics_collect_success{part=\"remote\"} ${remote_ok}"
  echo "# HELP rclone_remote_up 1, wenn der Speicher per rclone erreichbar ist (Zugang und Token gueltig), sonst 0."
  echo "# TYPE rclone_remote_up gauge"
  echo "rclone_remote_up{remote=\"${remote}\"} ${remote_up}"
} | write_prom "$dir/kopia-collector.prom" || log "kopia-collector.prom konnte nicht geschrieben werden"

exit 0
