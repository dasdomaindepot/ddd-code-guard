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
Die rechtliche Bewertung bleibt semantisch. Der deterministische Check
`verbraucherschutz` sucht bei Hinweisen auf eine Bestellstrecke nach den
Beschriftungen „Verträge hier kündigen“, „jetzt kündigen“, „Vertrag widerrufen“,
„Widerruf bestätigen“ und „zahlungspflichtig“ in `*.twig`, `*.vue` und
`*.html`. Er erkennt Bestellstrecken anhand von PayPal-/Stripe-Paketen in
`composer.json` oder `package.json` sowie Routen- und Template-Texten mit
`buchen`, `bestellen`, `checkout`, `abo`, `tarif`, `paket` oder `subscription`.
Fehlende Texte erscheinen unter den IDs `verbraucherschutz/312k`,
`verbraucherschutz/356a` und `verbraucherschutz/312j` als `WARN` in
`docs/.guard/results.json` und im Check-Log. Die Heuristik kann gleich eindeutige
Formulierungen, dynamische Texte und den rechtlichen Anwendungsbereich nicht
zuverlässig beurteilen. PHP-Attribut-Routen (`#[Route]`) und Beschriftungen aus
`translations/*.yaml` werden nicht erkannt. Für die eigentliche Prüfung gilt die
[Checkliste der Achse 13](../claude/skills/code-quality/references/semantic-review.md).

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

Der deterministische Check wertet eine gültige Zeile für den jeweiligen
Paragrafen als Ausnahme aus und kennzeichnet sie im Log als „Ausnahme bis …“.
Für testfeste Läufe kann `GUARD_TODAY=JJJJ-MM-TT` den Prüftag setzen.

## Dauerhafte B2B-Abschaltung

Ein nachweislich reines B2B-Projekt kann den deterministischen Check in
derselben Datei abschalten. Der Abschnitt braucht eine konkrete Begründung:

```markdown
## B2B-Abschaltung
Begründung: Vertragsabschlüsse sind ausschließlich für registrierte Geschäftskunden zugänglich.
```

Ohne eine nichtleere `Begründung:` läuft der Check normal. Eine Abschaltung
über `.ai/guard-profile.yml` oder `guard-policy.yml` gilt hier nicht.

Die neutralen Beispielprojekte unter `tests/semantic-review/fixtures/` zeigen
einen Verstoß, eine korrekte Umsetzung sowie gültige, abgelaufene und
unvollständige Ausnahmen. Ihre `expected-findings.json` ist die Soll-Liste für
ein semantisches Review. Die ausführbaren Scanner-Fixtures stehen unter
`tests/check-verbraucherschutz/fixtures/`.
