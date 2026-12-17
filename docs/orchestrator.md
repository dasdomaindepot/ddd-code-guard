# Orchestrator-Steckbrief

- Vikunja-Projekt: 138
- Push-Branch: develop
- Stage: keine
- Stage-Deploy: keiner

## Hinweise für die Sessions

- Das Repository ist öffentlich auf GitHub. Interne Hosts, Kundennamen, interne URLs und Ticketnummern gehören weder in Dateien noch in Commit-Nachrichten.
- `make test` führt die lokalen Selbsttests aus. Danach `make guard` ausführen.
- Die Web-Prüfungen erwarten eine laufende Webanwendung und melden hier `MISSING`.

## Laufmarke im Worktree

Bei einem deterministischen Prüflauf veröffentlicht `code-guard` atomar die
JSON-Datei `docs/.guard/running` im Stamm des Git-Worktrees. Ohne Git liegt
sie im Projektverzeichnis. Die Datei enthält `pid` als positive Ganzzahl,
`started_at` als ISO-8601-Zeitpunkt, `boot_id` als Linux-Boot-ID und
`start_ticks` als dezimale Zeichenfolge aus Feld 22 von `/proc/<pid>/stat`.
`started_at` dient der Anzeige. Die Identität ergibt sich aus Boot-ID,
PID und Start-Ticks im selben PID-Namensraum wie der Guard.

Die Claude- und Opencode-Lanes lesen die Marke aus dem betroffenen Worktree,
bevor sie Änderungen, einen weiteren Guard-Lauf oder eine Abgabe zulassen.
Eine passende Boot-ID und passende Start-Ticks bei einem lebenden Prozess
bedeuten, dass der Guard läuft. Eine andere Boot-ID, eine nachweislich
fehlende PID, ein Zombie oder abweichende Start-Ticks belegen das Ende des
markierten Prozesses. Dann darf die Lane fortfahren. Fehler beim Lesen oder
Auswerten melden die Lanes als unklar und lassen die Marke stehen. Eine
fehlende Marke gibt den Worktree frei.

Der Guard entfernt seine Marke beim regulären Ende und bei abfangbaren
Signalen (`HUP`, `INT`, `TERM`). Nach einem harten Abbruch ersetzt der nächste
Guard-Lauf eine nachweislich veraltete Marke. Ein weiterer Guard im selben
Worktree endet bei aktiver Marke mit Exit 2. Die Veröffentlichung benötigt
Linux procfs und `flock`.
