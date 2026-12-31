# Projektprofil

Das semantische Review prüft nicht jedes Projekt gleich. Ob ein Diff gegen
Mandantentrennung, Messenger-Wiederholungen oder Geldrundung geprüft werden
muss, hängt davon ab, was das Projekt überhaupt tut. Das hält das Profil fest.

Es liegt im Projekt unter **`.ai/guard-profile.yml`** und wird versioniert —
es beschreibt das Projekt, nicht einen einzelnen Lauf.

## Grundsatz: leer heißt unbekannt

Ein fehlender oder leerer Eintrag bedeutet **„unbekannt“**, nie „trifft nicht
zu“. Wer `mandanten` nicht ausfüllt, hat nicht erklärt, dass es keine Mandanten
gibt. Unbekanntes löst das Review selbst aus dem Code auf (siehe unten) und
nennt im Report, welche Annahmen es dabei getroffen hat.

Nur ein ausdrücklicher Wert schaltet eine Achse ab: `mandanten: keine`.

## Format

```yaml
version: 1

# pflicht | aus | verboten
commit_ticketnummer: pflicht

# webseite | webanwendung | intern | api | cli
projekt_art: webanwendung

# Anrede für deutsche Oberflächentexte: formell | informell
anrede:
  de: informell

# formular | oidc | api_token | http_basic | keine — mehrere möglich
auth: [formular]

# keine | spalte | datenbank | schema
mandanten: spalte
# Nur bei mandanten != keine: woran der Mandant hängt
mandanten_feld: organisation
# Wo die Isolation zentral erzwungen wird (Doctrine-Filter, Voter, Repository-Basis)
mandanten_durchsetzung: src/Doctrine/OrganisationFilter.php

# Messenger-Transports mit asynchroner Verarbeitung; [] = keine
messenger: [async]

# Rechnet das Projekt mit Geldbeträgen?
geldbetraege: ja

# mysql | mariadb | postgresql | sqlite
datenbank: mariadb

# symfony-docker | managed-server | kubernetes
deployment: symfony-docker

# Pfade, die eine öffentliche API bilden (Vertrag mit Dritten)
oeffentliche_api: [/api/v1]

# Fremde Hosts, die beim ersten Seitenaufruf laden DÜRFEN (Check third-party).
# Hausstandard ist: nichts Fremdes vor einem Klick. Jede Freigabe braucht einen
# Grund, sonst zählt sie nicht.
externe_quellen:
  - host: js.zahlungsanbieter.example
    grund: Zahlungsformular muss laut Anbieter von dessen Server geladen werden.

# Externe Dienste, an die geschrieben wird (Zahlung, Versand, Mail, Webhooks)
externe_dienste: [Stripe, DHL]

# Abläufe, deren Fehler Geld oder Kundendaten kosten
kritische_ablaeufe:
  - Bestellung abschließen
  - Zahlungseingang per Webhook

# Fachliche Invarianten, die nie verletzt werden dürfen
invarianten:
  - Eine Bestellnummer ist eindeutig.
  - Ein Kunde sieht nur Bestellungen seiner Organisation.

# Bewusste, begründete Ausnahmen. Regel-IDs wie im Report.
ausnahmen:
  - achse: injection
    pfad: src/Command/Migration/
    grund: Einmalige Import-Befehle, nur per CLI, Eingaben aus eigener Datei.
  # Statt einer Achse kann eine Ausnahme auf eine Regel-ID zeigen:
  - regel: app-static/H8
    pfad: src/Legacy/
    grund: Altcode, wird mit dem Umbau Q1/2027 ersetzt.

# Ganze deterministische Checks abschalten.
checks_aus:
  - check: apple-design
    grund: Internes Admin-Werkzeug ohne Design-Anspruch.
    ablaufdatum: 2027-06-30

# Projektdateien aus dateibasierten Checks nehmen.
dateien_aus:
  - muster: public/legacy/**
    grund: Eingekauftes Theme.
  - pfad: src/Generated/
    grund: Generierter Code.

# Erwartete Regeneration bei der Nebenwirkungsprüfung berücksichtigen.
generierte_dateien:
  - pfad: config/reference.php
    grund: Symfony erzeugt die Referenz beim Aufwärmen des Caches.
```

Alle Schlüssel sind optional. Ein Projekt ohne Profil ist erlaubt — dann ist
alles unbekannt.

## Commit-Nachrichten

`commit_ticketnummer` aktiviert `commit-message` im Guard. `pflicht` verlangt
eine Referenz aus `#` und Ziffern als eigenständigen Ausdruck, etwa in einer
`Refs`-Zeile. `verboten` meldet jede solche Referenz. `aus` erlaubt Nachrichten
mit und ohne Referenz. Alle drei Einstellungen prüfen Sprache und Umlautersatz.
Ohne den Schlüssel überspringt der Guard diesen Check, damit bestehende
Projekte selbst über die Einführung entscheiden. Dieses Repository verwendet
`verboten`.

`bin/check-commit-message .` prüft wie der Guard die Nachricht von `HEAD`.
Frühere Commits bleiben unberührt. Für eine bereinigte Nachricht vor dem Commit
liest `--datei PFAD` eine UTF-8-Datei und `--datei -` die Standardeingabe. Beim
direkten Aufruf gilt ohne Profil `aus`. Exit `0` bedeutet bestanden, `1` meldet
Regelverstöße und `2` einen Konfigurations- oder Eingabefehler.

Die Sprachprüfung betrachtet den Betreff und die Textabsätze. Sie meldet typische englische
Anfangsverben oder mehrere englische Funktionswörter, wenn deutsche Merkmale
fehlen. Sehr kurze, mehrsprachige oder fachwortlastige Texte bleiben
mehrdeutig und können die Heuristik in beide Richtungen täuschen. Die
[Wortliste](../bin/lib/commit_message_umlaute.txt) erfasst bekannte
Umlautersatzformen als ganze Wörter in Betreff und Text. Unbekannte Beugungen
und Zusammensetzungen können passieren. URLs, Code in Backticks und ein
abschließender Absatz aus üblichen Git-Trailern werden bei der Sprach- und
Wortprüfung übersprungen. Die Ticketregel betrachtet die ganze Nachricht.

## Anrede in Oberflächentexten

Mit `anrede.de: formell` oder `anrede.de: informell` aktiviert das Projekt
die Hausregel `house-rules/R11`. Die Kurzform `anrede: informell` gilt ebenfalls
für Deutsch. Aktuell prüft die Regel Deutsch (`de`, einschließlich regionaler
Varianten wie `de-CH`). Ohne gültige deutsche Vorgabe entsteht kein Anredebefund.
R11 läuft auch in Projekten ohne Composer.

Die Regel liest statischen Text und die Textattribute `alt`, `aria-label`,
`label`, `placeholder` und `title` in Twig-, Vue- und HTML-Dateien. Sie
überspringt Kommentare, Template-Ausdrücke sowie Inhalte von `script`, `style`,
`pre`, `code` und Vue-`i18n`-Blöcken. In `translations/`-Verzeichnissen
prüft sie YAML- und JSON-Werte und XLIFF-`target`-Texte. Die Fundstelle eines
Katalogeintrags oder Textattributs zeigt auf dessen Beginn beziehungsweise
auf den Beginn des Tags.

Die Sprache stammt aus `lang` am HTML-Wurzelelement, der Zielsprache im XLIFF
oder der Dateiendung vor dem Format, etwa in `kontakt.de.html.twig` oder
`messages.de_CH.yaml`. Kataloge können auch direkt nach dem Sprachcode benannt
sein, etwa `de.json`. Ohne Sprachangabe gilt Deutsch. Abhängigkeiten,
Build-Ausgaben, Tests, Dokumentation und versteckte Verzeichnisse werden bei
der Dateisuche übersprungen. `dateien_aus` und Ausnahmen für
`house-rules/R11` gelten wie bei anderen Hausregeln.

Die Heuristik erkennt etwa „Melden Sie sich an“, „Ihre Bestellung“ und
„Prüfe deine Angaben“. Ein alleinstehendes „Sie“ bleibt wegen der möglichen
dritten Person unbeurteilt. Formulierungen ohne Anredepronomen, weitere
mehrdeutige Formulierungen und zur Laufzeit erzeugte Texte können außerhalb
der Erkennung liegen.

## Welche Achse wann läuft

| Achse | läuft, wenn … | abgeschaltet nur durch |
|---|---|---|
| 1 Anforderungsdeckung | immer | — |
| 2 Erfundene Symbole | immer | — |
| 3 Autorisierung | `auth` ≠ `[keine]` | `auth: [keine]` |
| 4 Datenbank und Migration | der Diff Entities, Repositories oder Migrationen berührt | — |
| 5 Architektur | immer, nur gegen niedergeschriebene Regeln | — |
| 6 Mandantentrennung | `mandanten` ≠ `keine` | `mandanten: keine` |
| 7 Injection und Mass Assignment | der Diff Eingaben verarbeitet (Controller, Formulare, Deserializer, Commands, Message-Handler) | — |
| 8 Datenabfluss | der Diff Antworten, Serialisierung, Logs oder Fehlermeldungen berührt | — |
| 9 Integrationen und Wiederholungen | der Diff externe Dienste, Webhooks oder Messenger-Handler berührt | — |
| 10 Fehlerbehandlung | der Diff `try`/`catch`, Fehlerpfade oder Fallbacks enthält | — |
| 11 Nebenläufigkeit und Datenintegrität | der Diff Schreibpfade berührt | — |
| 12 Design nach Apple HIG | der Diff UI-Dateien berührt | `projekt_art: intern` oder `apple-design` in `checks_aus` |
| 13 Verbraucherschutz | eine selbst buchbare Verbraucher-Bestellstrecke existiert, unabhängig vom Diff | nachweislich reines B2B; für den deterministischen Check mit Begründung in `docs/code-guard-ausnahmen.md` |

## Unbekanntes aus dem Code auflösen

Fehlt ein Wert, bestimme ihn — und nenne im Report die Quelle:

| Wert | Quelle |
|---|---|
| `auth` | `config/packages/security.yaml`: `form_login`, `json_login`, `http_basic`, `custom_authenticators`; OIDC an `access_token`/`oauth`/`oidc`-Konfiguration |
| `mandanten` | Entity-Felder oder Filter wie `tenant`, `organisation`, `mandant`, `company`, `client` an mindestens zwei Entities; Doctrine-SQL-Filter; eine Subdomain oder ein Routenparameter, der den Mandanten wählt |
| `messenger` | `config/packages/messenger.yaml`, `transports` mit `async` |
| `geldbetraege` | Felder `price`, `amount`, `total`, `betrag`, `preis`, `summe`, `netto`, `brutto`; `moneyphp/money` in `composer.lock` |
| `datenbank` | `DATABASE_URL` in `.env` |
| `deployment` | Includes in `.gitlab-ci.yml` (`symfony-docker/deploy.yml`, `managed-server`) |

Findest du Hinweise auf Mandanten, aber kein Profil, prüfe Achse 6 — im Zweifel
lieber prüfen als eine Lücke übersehen. Im Report steht dann: „Profil fehlt,
Mandantentrennung aus `src/Entity/…` abgeleitet“.

## Erwartete Regeneration: `generierte_dateien`

Jeder Eintrag braucht einen wörtlichen, projektrelativen Dateipfad mit
Schrägstrichen als Trenner und einen nichtleeren `grund`. Der Guard meldet
ungültige Einträge als Profilbefund. Metazeichen im Pfad gelten wörtlich.

Bei der Nebenwirkungsprüfung vergleicht der Guard Git-Status und Prüfsummen
ohne die erwarteten Änderungen an den angegebenen regulären Dateien.
Das umfasst ungestagte Änderungen an Dateien mit unverändertem Index und
neu erzeugte ungetrackte Dateien. Andere Pfade, gestagte Änderungen,
Löschungen versionierter Dateien und Dateitypwechsel bleiben in der Prüfung.
Die regulären Checks, einschließlich `gate-integrity`, laufen weiterhin.

Die Symfony-Referenz kann versioniert bleiben. Der Guard lässt die
regenerierte Datei im Worktree und der Diff bleibt mit
`git diff -- config/reference.php` sichtbar.

## Ganze Checks abschalten: `checks_aus`

Jeder Eintrag braucht eine bekannte `check`-ID und einen nichtleeren `grund`.
Fehlt der Grund, wird der Eintrag ignoriert und das Profil meldet einen Befund.
Unbekannte IDs geben einen Hinweis. `ablaufdatum` funktioniert wie bei
`ausnahmen`; abgelaufene Einträge gelten nicht und werden mit Datum gemeldet.
Der Guard zeigt abgeschaltete Checks auch bei `--only` als `SKIPPED` mit Grund
in der Konsole und in `results.json`. `--list` nennt den Grund ebenfalls.
`projekt_art: intern` schaltet `apple-design` implizit ab, sofern der Check
nicht bereits ausdrücklich in `checks_aus` steht.

Neue Abschaltungen blockierender Checks bewacht `gate-integrity` als G9.
Beratende Checks sind davon ausgenommen. Eine `Guard-Ausnahme: <Grund>`-Zeile
im Commit macht den dadurch eindeutig verursachten G9-Befund zum Hinweis.

## Dateien ausschließen: `dateien_aus`

`muster` ist ein Glob; `**` greift auch über Verzeichnisgrenzen. `pfad` ist
ein Dateipfad oder Verzeichnispräfix. Jeder Eintrag braucht `grund`; fehlende
Gründe und abgelaufene Einträge gelten nicht. Die dateibasierten Checks
(`apple-design`, `app-static`, `error-visibility`, `migrations`,
`house-rules`, `url-sinks`) überspringen betroffene Dateien und melden einmal die Anzahl.
`secrets`, `gate-integrity`, `auth-policy` und `versions` berücksichtigen
`dateien_aus` ausdrücklich nicht, damit Geheimnisse, Abschwächungen von Gates,
Login-Regeln und Supportende sichtbar bleiben. Wer einen davon nicht will,
schaltet ihn über `checks_aus` ab, und das bewacht G9. Make-basierte
Werkzeuge wie PHPStan, phpcs und Tests nutzen ihre eigene Konfiguration.
Neue `dateien_aus`-Einträge meldet G9 als Hinweis. Im semantischen Review
gelten die Dateiausschlüsse für alle Achsen und stehen im Report.

## Ausnahmen

Bestehende Review-Ausnahmen mit `achse:` oder `regel:` bleiben gültig. Für die
Verbraucherschutz-Achse 13 gilt ausschließlich die befristete Ausnahme aus
`docs/code-guard-ausnahmen.md` mit Behebungsticket und Ablaufdatum (siehe
`semantic-review.md`); allgemeine Review-Ausnahmen hier greifen dort nicht.
Eine dauerhafte Abschaltung des deterministischen Checks für reine
B2B-Projekte steht mit Pflicht-Begründung ebenfalls in dieser Datei.
`verbraucherschutz` in `checks_aus` hat keine Wirkung.
Für die Checks `form-protection`, `web-content`, `web-exposure` und `gate-integrity`
verwendet derselbe Abschnitt `check:` und optional `befund:`. Ohne `befund`
gilt der Eintrag für alle Befunde des Checks. `pfad:` bezeichnet bei Web-Checks
den URL-Pfad. Bei `gate-integrity` muss `pfad:` wörtlich dem vollständigen Ziel
des Befunds entsprechen. Ein Punkt oder Platzhalter in `pfad:` zählt dort als
wörtliches Zeichen. `muster:` verwendet die Glob-Syntax. Ohne beide Ziele
gilt die Ausnahme für jeden passenden Befund, außer bei G9 für neue
Check-Abschaltungen (siehe unten). `grund:` ist Pflicht. Fehlt er, erscheint
„Ausnahme ohne Begründung“ als eigener Befund. Unterdrückte Befunde erscheinen
mit „bewusst ausgenommen“ und Grund als Hinweis und zählen nicht für den Exit-Code.

`ablaufdatum: JJJJ-MM-TT` beendet die Ausnahme nach dem angegebenen Tag. Danach
erscheint der ursprüngliche Befund wieder und ein Hinweis „Ausnahme abgelaufen
seit …“. `nur_umgebung: dev` verlangt einen X-Debug-Token-Header oder die
Symfony-Toolbar in der lokalen Antwort. Bei `gate-integrity` ist dieses Feld
wirkungslos, da kein Webserver geprüft wird. Eine `Guard-Ausnahme: <Grund>`-Zeile
gilt für Befunde, die sich eindeutig dem Commit mit dieser Zeile zuordnen lassen.
Spätere Änderungen derselben Datei lassen die Ausnahme bestehen, solange der
Befund diesem Commit zugeordnet bleibt. Weitere oder nicht eindeutig zuordenbare
Abschwächungen bleiben blockierend.

Für Hausregeln verwendet `regel:` die vollständige ID aus dem Report. Ein
optionales `muster:` grenzt die Ausnahme per Glob auf projektrelative
Dateipfade ein. Ohne `muster:` gilt sie für alle Befunde dieser Regel.

```yaml
ausnahmen:
  - check: form-protection
    befund: honeypot
    pfad: /dev-login
    nur_umgebung: dev
    grund: Entwicklungsformular ist nur lokal erreichbar.
  - check: gate-integrity
    befund: G3
    pfad: config/reference.php
    grund: Von Symfony generierte Referenzdatei.
  - check: gate-integrity
    befund: G9
    pfad: .ai/guard-profile.yml#checks_aus.versions
    ablaufdatum: 2027-03-31
    grund: Versionsprüfung vorübergehend ausgesetzt.
  - check: web-content
    befund: canonical
    muster: /hilfe/*
    ablaufdatum: 2027-12-31
    grund: Dokumentationsseiten werden später vereinheitlicht.
  - regel: house-rules/R3
    muster: docker/php/*.ini
    grund: Zeitstempel werden in UTC gespeichert und bei der Ausgabe umgerechnet.
```

Ein internes Werkzeug hinter SSO kann so beschrieben werden:

```yaml
version: 1
projekt_art: intern
auth: [oidc]
ausnahmen: []
```

Bei `intern` entfallen SEO-Befunde (`web-content`: `meta-description`,
`canonical`, `h1`, `title-unique`, `description-unique`) und der gesamte
Formular-Spamschutz (`form-protection`) mit sichtbarem Hinweis. Barrierefreiheit
(darunter `title` als Seitentitel nach WCAG 2.4.2, `lang`, `label`, `main`,
Skip-Link) und Favicons bleiben aktiv. Der Profilentwurf schlägt
`intern` nur bei eindeutig geschützter Startseite und ausschließlicher OIDC-
Anmeldung vor.

### Befund-Schlüssel

| Check | Schlüssel |
|---|---|
| `form-protection` | `honeypot` |
| `web-content` | `lang`, `title`, `meta-description`, `canonical`, `viewport`, `viewport-zoom`, `h1`, `alt`, `alt-placeholder`, `accessible-name`, `label`, `duplicate-id`, `doctype`, `charset`, `charset-position`, `mixed-content`, `mixed-form`, `main`, `password-autocomplete`, `password-paste`, `json-ld`, `title-unique`, `description-unique` |
| `web-exposure` | `secret-file`, `http-status`, `stacktrace`, `cookie-flags`, `https-redirect`, `cors` |
| `gate-integrity` | `G1`, `G2`, `G3`, `G4`, `G5`, `G6`, `G7`, `G8`, `G9` |

Bei einem neu hinzugekommenen PHPCS-`exclude-pattern` verwendet G3 dessen
XML-Textinhalt (einschließlich CDATA) als Ziel. Das gilt auch beim Austausch
eines Musters oder beim Wechsel seines Geltungsbereichs.
Für `<exclude-pattern>config/reference.php</exclude-pattern>` lautet
`pfad:` daher `config/reference.php`. Enthält das PHPCS-Muster Regex-Zeichen,
gehören diese zum wörtlichen Ziel. Die Konfigurationsdatei ist das Ziel
bei Befunden zu ausgeschlossenen Sniffs, Ignore-Argumenten, Severity,
Include-Mustern und entfernten oder ausgetauschten Regeln. Befunde zu
ungültigem, unlesbarem oder nicht auswertbarem XML bleiben auch mit
Guard-Ausnahme bestehen.

Für die von Symfony mit `secrets:generate-keys` und `secrets:set` erzeugten
Tresordateien hat G3 eine feste Ausnahme. In `phpcs.xml` und `phpcs.xml.dist`
ist `<exclude-pattern>config/secrets/</exclude-pattern>` ohne Eintrag im
Projektprofil zulässig. Die Ausnahme gilt für genau diesen Musterinhalt
einschließlich des abschließenden Schrägstrichs. Ausschlüsse wie `config/`,
`config/secrets/*` und `config/secrets/stage/` prüft G3 weiterhin.

G9 meldet jede neue Abschaltung unter dem Ziel
`.ai/guard-profile.yml#checks_aus.<check>`. Für eine Ausnahme muss `pfad:`
genau diesem Ziel entsprechen. Im Beispiel gilt die Ausnahme nur für
`versions`. Eine Ausnahme für die ganze Datei `.ai/guard-profile.yml`, ein
Glob in `muster:` oder ein Platzhalter in `pfad:` allein gibt keine neue
Check-Abschaltung frei. Bei anderen G9-Befunden zur Profildatei lautet das
wörtliche Ziel `.ai/guard-profile.yml`.

## Einladungslinks

Nur für Projekte ohne Passwort-Login mit einer gemeinsamen Prüfmethode für
alle Einstiegsrouten. Ohne diesen Eintrag bleibt die Passwortprüfung aktiv.

```yaml
auth-policy:
  modus: einladungslink
  parameter: inviteKey
  datei: src/Controller/InviteController.php
  methode: resolveKey
  # nginx: config/nginx/invite.inc
```

Pfade sind relativ zum Projekt. Pro Datei eine Controllerklasse verwenden.
`code-guard --only auth-policy` meldet die drei Ergebnisse unter `auth-policy`
in `docs/.guard/results.json` und in `docs/.guard/logs/auth-policy.log`.
Jeder fehlende Nachweis ergibt FAIL. Ungültige Profilangaben führen zu
einem Konfigurationsfehler. Eine security.yaml ist in diesem Modus entbehrlich.

- **Schlüsselmuster** – Die Methode liest etwa
  `$key = $request->query->get('inviteKey');` und verwirft ungültige Werte mit
  `if (!preg_match('/^[a-zA-Z0-9_\\-]{8,64}$/', (string) $key)) { return false; }`.
  Auch `self::KONSTANTE`, `return null` und `throw` werden erkannt.
  Die verankerte Zeichenklasse muss mindestens acht Zeichen verlangen.
- **Rate-Limit** – Vor der Übernahme in die Sitzung muss die Methode z. B.
  `if (!$limiter->consume(1)->isAccepted()) { throw new TooManyRequestsHttpException(); }`
  enthalten. Alternativ unter `nginx` ein direkt für alle Einstiege eingebundenes
  Include ohne Blockklammern mit z. B. `limit_req zone=invite burst=5;` angeben.
  Im Review die Abdeckung aller Routen, die Einbindung und die Zonendefinition
  prüfen. Der statische Check kennt weder den laufenden Server noch alle PHP-Kontrollflüsse.
- **Sitzungsdauer** – Unter `framework.session` in `config/packages/*.yaml`,
  `when@prod` oder `config/packages/prod/*.yaml` muss `cookie_lifetime` oder
  `gc_maxlifetime` eine positive ganze Zahl in Sekunden sein. Dynamische
  Werte und reine Testkonfiguration reichen als Nachweis nicht aus.
