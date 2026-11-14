# Verbraucherschutz im semantischen Review

Rechtsstand: November 2026 (Normtexte am 14.11.2026 geprüft).

`references/semantic-review.md`, Achse 13, prüft bei einer selbst buchbaren
Verbraucher-Bestellstrecke den aktuellen Projektstand. Die Prüfung läuft auch
dann, wenn der Diff den Checkout nicht berührt. Eine rein manuelle B2B-Buchung
ist kein Auslöser; bei unklarer B2B/B2C-Einordnung gibt es eine Warnung.

- [§ 312k BGB](https://www.gesetze-im-internet.de/bgb/__312k.html): Für online
  abschließbare entgeltliche Dauerschuldverhältnisse braucht es eine jederzeit
  erreichbare Kündigungsschaltfläche, Bestätigungsseite, speicherbare Erklärung
  und sofortige elektronische Eingangsbestätigung in Textform.
- [§ 356a BGB](https://www.gesetze-im-internet.de/bgb/__356a.html): Seit
  19.06.2026 braucht ein online geschlossener Fernabsatzvertrag mit Widerrufsrecht
  während der Widerrufsfrist eine hervorgehobene Widerrufsfunktion mit zweitem
  Bestätigungsschritt und unverzüglicher Eingangsbestätigung.
- [§ 312j Abs. 3 BGB](https://www.gesetze-im-internet.de/bgb/__312j.html): Der
  letzte Button einer entgeltlichen Verbraucherbestellung muss die Zahlungspflicht
  eindeutig benennen.
- AGB und Widerrufsbelehrung müssen mit Kündigungs- und Widerrufswegen im Code
  übereinstimmen. [Art. 246a § 1 Abs. 2 EGBGB](https://www.gesetze-im-internet.de/bgbeg/art_246a__1.html)
  verlangt gegebenenfalls Angaben zur Widerrufsfunktion. Versprochene
  Bestätigungsmails müssen tatsächlich ausgelöst werden.

Belegte Verstöße sind `BLOCKER`: Das Risiko betrifft Abmahnungen und die
Wirksamkeit beziehungsweise Frist einer Verbraucherklärung. Bei § 312k kann
eine fehlende Schaltfläche außerdem eine fristlose Kündigung ermöglichen.
Der Auditor nennt Paragraf, Datei und Zeile sowie den nachvollzogenen Ablauf.
Diese Regel ist semantisch; ein deterministischer Scanner gehört nicht dazu.

## Befristete Ausnahme im geprüften Projekt

Eine bekannte Lücke kann das Projekt in `docs/code-guard-ausnahmen.md` als
Tabelle mit den Spalten `Paragraf | Fundstelle | Behebungsticket | Ablaufdatum`
eintragen. Beispiel:

```markdown
| Paragraf | Fundstelle | Behebungsticket | Ablaufdatum |
|---|---|---|---|
| § 312k BGB | templates/checkout.html.twig:20 | #1234 | 2026-11-30 |
```

Nur ein passender Eintrag mit Ticketnummer und gültigem Datum mindert den
Befund bis einschließlich des Ablauftags auf `LOW`/`WARN`. Ab dem Folgetag,
ohne Ticketnummer oder ohne gültiges Datum bleibt er `BLOCKER`. Der Report
nennt das Behebungsticket und den ursprünglichen BLOCKER-Grund. Einträge
gelten nur für den bezeichneten Paragrafen und die Fundstelle, nicht für
andere Pflichten.

Die neutralen Beispielprojekte unter `tests/semantic-review/fixtures/` zeigen
einen Verstoß, eine korrekte Umsetzung sowie gültige, abgelaufene und
unvollständige Ausnahmen. Ihre `expected-findings.json` ist die Soll-Liste für
ein semantisches Review. `make test` und `make rule-coverage` bleiben auf die
deterministischen Checks beschränkt.
