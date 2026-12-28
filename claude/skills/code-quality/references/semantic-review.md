# Semantisches Review

Diese Achsen laufen **nach** `bin/code-guard`. Alles, was ein Werkzeug messen
kann, hat das Script bereits gemessen — hier prüfst du nur, was keinen Linter
hat. Wenn du hier Zeit auf Dinge verwendest, die PHPStan ohnehin findet, ist der
Lauf verschwendet.

Grundlage ist der **Diff**, nicht das ganze Projekt — mit der ausdrücklich
genannten Ausnahme für Verbraucherschutz in Achse 13:
`git diff <base>...HEAD` plus die uncommitteten Änderungen. Die Basis und die
Liste der geänderten Dateien stehen in `docs/.guard/results.json` unter
`git.base_ref` und `git.changed_files`.
Lies `.ai/guard-profile.yml` vor allen Achsen: Dateien unter `dateien_aus`
überspringst du in jeder Achse und nennst Pfad und Grund im Report.

Jeder Befund braucht Pfad, Zeile und eine Severity aus `guard-policy.yml`.
Ohne Codebeleg für den behaupteten Fehler ist es kein Befund. Eine offene
Prüffrage kann höchstens als `LOW` mit „Vermutung“ im Titel stehen; sie behauptet
keine Ausnutzbarkeit und hebt das Verdikt nie.

**Rangfolge der Severity:** Nennt eine Achse eine Severity ausdrücklich (etwa
„Datenleck zwischen Mandanten bei Kundendaten: BLOCKER“), gilt sie vor den
allgemeinen Beschreibungen in `guard-policy.yml`, sofern der beschriebene
Angriffsweg und die Wirkung belegt sind. Bei Sicherheitsbefunden prüfst du
zusätzlich das Bewertungsraster unten. Die Policy regelt Schwellen und Stufen,
die Achse ist die speziellere Regel.

**Ein Defekt, ein Befund:** Trifft dieselbe Ursache mehrere Achsen (ein
Mandant aus dem Request ist Achse 3 und 6), wird daraus **ein** Befund. Er
steht unter der Achse mit der höchsten Severity, die übrigen folgen in Klammern
(„Achse 6 (+3)“), und er zählt einmal gegen die Schwellen. Nennen zwei Achsen
für denselben Defekt unterschiedliche Severities, gilt die **höchste**.

Wo ein Defekt endet, entscheidet die **Behebung**: Was mit einer Änderung
behoben ist, ist ein Befund. Ein ungesicherter Webhook ohne Signaturprüfung, ohne
Idempotenz und ohne Payload-Prüfung sind drei Befunde — drei Änderungen.

**Befunde außerhalb der Achsen** sind erlaubt, wenn sie belegt sind — etwa ein
abgeschalteter CSRF-Schutz oder `flush()` ohne Validierung. Sie stehen unter
„Sonstiges“, die Severity folgt den Beschreibungen in `guard-policy.yml`.

## Gegenprüfung von Sicherheitsbefunden

Nach der Methodik in `references/cf-security/SKILL.md` braucht ein Fund einen
Angreifer mit geringerem Vertrauen, eine akzeptierte Eingabe oder Aktion, die
beabsichtigte Kontrolle, eine überschrittene Vertrauensgrenze, einen betroffenen
Principal oder eine Ressource und ein konkretes Ergebnis. Fehlt eines davon,
ist es kein Fund.

Wende diese Regeln im Diff-Review auf jeden behaupteten Angriffsweg an; sie
gelten ebenso für eine spätere Tiefenprüfung. Beginne bei der Rolle des
Angreifers, nicht bei der gefährlich aussehenden Senke. Halte für den Fund und
**jeden Schritt einer Kette** fest:

1. **Einstieg und Rechte:** Welche Rolle kann Route, API, Formular, Webhook oder
   Befehl tatsächlich erreichen? Prüfe `security.access_control` in seiner
   Reihenfolge, `#[IsGranted]`, Voter und vorgelagerte Prüfungen sowie Präfixe
   wie `/crm` und `/admin`. Ein öffentlicher Methodenaufruf macht eine
   geschützte Route nicht öffentlich.
2. **Kontrolle über die Daten:** Wer kann den konkreten Wert schreiben oder
   ändern, der zur nächsten Stufe und schließlich in die Senke fließt?
   Unterscheide Request-Eingaben, eigene Datensätze, fremde Datensätze,
   importierte Daten und Werte, die nur Admins oder Operatoren pflegen.
   „Betrifft nur denselben Nutzer“ gilt nur, wenn dieselbe Person den Wert
   verfasst **und** das Ergebnis sieht. Wer eine Datei hochlädt oder einen
   Datensatz öffnet, hat den Inhalt nicht unbedingt verfasst: Kommt er von
   Dritten oder können ihn andere Nutzer derselben Organisation ändern, ist
   der Verfasser der Angreifer und der Betrachter das Opfer. Lässt der Code
   offen, woher der Inhalt stammt, ist der Fund „bedingt gültig“.
3. **Durchgehender Weg:** Belege Übergabe, Prüfung und Wirkung bis zur Senke
   mit Codepfaden. Benenne bei jedem Übergang die benötigten Rechte. Eine Kette
   zählt nur, wenn **derselbe genannte Angreifer** alle Schritte ausführen oder
   auslösen kann; ein unerreichbares Glied unterbricht sie.

**Verwerfen statt aufblasen:** Melde keinen Sicherheitsbefund, wenn der
nachvollzogene Weg nur eine abgewiesene Anfrage, ein DoS- oder Quote-Problem
zeigt; wenn der Angreifer den wirksamen Wert nicht kontrolliert (etwa weil ihn
nur Admins oder Operatoren setzen); wenn lediglich Code-Hygiene ohne konkrete
Ausnutzbarkeit fehlt; oder wenn ein nötiger Schritt im Code nicht belegt ist.
Ein eigenständiges Verfügbarkeitsproblem darf unter seiner passenden Achse
bewertet werden, sofern dessen Wirkung belegt ist. Dokumentiere einen
verworfenen Verdacht knapp mit dem entscheidenden Gegenbeleg, statt ihm eine
Severity zu geben.

**Nicht melden** (Quelle: `references/cf-security/SKILL.md`): bloße
Checklistenabweichungen; zusätzliche Schutzschichten ohne erreichbare
Grenzverletzung; Tests gegen Live- oder geteilte Systeme; vermutetes Proxy-,
Provider-, Browser-, Identitäts- oder Deploymentverhalten; Auswirkungen nur
auf denselben Principal; stärkere Folgen als beobachtet; unstrukturierte,
nicht prüfbare Verdachte; unveränderte Altfunde als neue Funde; Severity für
`bedingt`; Berichte vor Gegenprüfung oder mit Widerspruch zu den Funddaten.

**Bedingt gültig:** Hängt die Wirkung von Produktionsdaten oder der
Deploy-Konfiguration ab, benenne die fehlende Voraussetzung ausdrücklich und
kennzeichne den Fund als „bedingt gültig“. Belege den Codepfad, unterscheide
nachgewiesene Voraussetzungen von Annahmen und fordere die gezielte Prüfung
der offenen Voraussetzung an. Setze weder die ungünstigste Produktion still
voraus noch mache aus einer unbelegten Voraussetzung einen sicheren `BLOCKER`.

### Bewertungsraster

Leite die Severity aus vier Fragen ab: Von welcher Position startet der
Angreifer (anonym, angemeldet, privilegiert)? Welche zusätzlichen Rechte
braucht er? Muss ein anderer Nutzer einen Link öffnen, Inhalte ansehen oder
eine weitere Aktion ausführen? Welche **belegte** Wirkung tritt ein (etwa
Datenzugriff, Rechtegewinn, Änderung oder bloßer Bedienfehler)? Notiere diese
vier Antworten beim Befund. Die Severity-Beispiele der Achsen gelten für ihren
jeweils ausnutzbaren Fall; fehlt dessen Voraussetzung, bewerte nur die
nachgewiesene Wirkung.

| Severity | Sicherheitswirkung und erreichbarer Angriffsweg |
|---|---|
| `BLOCKER` | Ohne hohe Vorrechte erreichbarer Weg zu besonders schwerem Schaden, etwa fremden Kundendaten, wirksamer Rechteübernahme oder Ausführung im Administrationskontext. Erforderliche Nutzerinteraktion und Datenkontrolle sind belegt. |
| `HIGH` | Erreichbarer Weg zu erheblichem Datenzugriff oder wirksamer Manipulation; ein normal angemeldeter Nutzer oder ein plausibel erreichbares Opfer kann ihn auslösen. Auch XSS mit belegtem Opferpfad und erheblicher Wirkung fällt hierher. |
| `MEDIUM` | Begrenzte, aber konkrete Wirkung mit zusätzlichen Rechten, Nutzerinteraktion oder eng begrenztem Ziel. Ein unvalidierter typisierter Parameter zählt nur, wenn seine tatsächliche Wirkung gezeigt ist. |
| `LOW` | Kleine, belegte Wirkung ohne weiterreichende Ausnutzung; offene Prüffragen bleiben ausdrücklich Vermutungen und zählen nicht als Sicherheitsnachweis. |

Die Cloudflare-Anker (`references/cf-security/SKILL.md`) präzisieren dieses
Raster: critical → `BLOCKER` (anonyme Codeausführung, voller Datenspeicherzugriff
oder beliebige Kontoübernahme), high → `HIGH` (vollständige Umgehung einer
wirksamen Sicherheitskontrolle), medium → `MEDIUM` (echte Grenzverletzung mit
enger Wirkung oder seltenen Voraussetzungen), low → `LOW` (geringe belegte
Wirkung), informational → `LOW` mit Hinweis „nur informativ“. Die Trennfrage
zwischen `HIGH` und `MEDIUM` lautet: Hebt das belegte Ergebnis eine ausdrückliche
Kontrolle für eine folgenschwere Aktion vollständig auf oder schwächt es sie
nur? Die belegte Wirkung begrenzt die Severity.

Für eine Kette bewerte jeden Übergang einzeln. Übernimm nicht die Severity der
letzten Senke, wenn ein früherer Schritt nur unter engeren Rechten oder mit
geringerer belegter Wirkung funktioniert: Die Gesamtkette darf nicht höher als
ihr schwächstes **erreichbares** Glied eingestuft werden. Eigenständige,
vollständig belegte Teilwege können eigene Befunde sein; dieselbe Ursache
bleibt gemäß „Ein Defekt, ein Befund“ einmal gezählt.

## Schritt 0 — Projektprofil

Lies zuerst `.ai/guard-profile.yml` des Projekts (Format und Regeln in
`project-profile.md`). Es entscheidet, welche Achsen laufen: Mandantentrennung
nur mit Mandanten, Autorisierung nur mit Anmeldung. Fehlt das Profil oder ein
Wert, ist er **unbekannt, nicht „trifft nicht zu“** — bestimme ihn aus dem Code
und nenne im Report, woraus. Eine Achse ist nur dann `N/A`, wenn das Profil sie
ausdrücklich abschaltet, der Diff ihren Gegenstand nicht berührt oder die
Achse selbst einen Grund nennt (Achse 5: keine niedergeschriebenen Regeln).
Achse 13 wird bei belegtem Verbraucher-Checkout nie allein wegen eines
unberührten Diffs `N/A`.

Das Ergebnis von Schritt 0 steht im Report unter „Projektprofil“: gelesene
Werte, abgeleitete Werte mit Quelle, offen gebliebene Werte.

## Rückgriff auf Sicherheitswissen

Bei sicherheitsrelevanten Diffs lies die passende Fachreferenz aus
`references/cf-security/` im Beratungsmodus. Es folgt kein vollständiger
Cloudflare-Ablauf und es entstehen keine zusätzlichen Artefakte:

| Diff berührt | Fachreferenz |
|---|---|
| Authentifizierung, `security.yaml`, Voter, Controller-Routen | `WEB-PROTOCOL-AND-AUTH.md` |
| Uploads | `WEB-PROTOCOL-AND-AUTH.md`, `DATA-ISOLATION-AND-LIFECYCLE.md` |
| Webhooks, Messenger-Handler | `PROTOCOLS-RPC-AND-MESSAGING.md` |
| Templates mit `\|raw` | `CLIENT-SIDE.md` |
| Externe HTTP-Aufrufe | `WEB-PROTOCOL-AND-AUTH.md` |

Liegt `docs/security/` im Projekt vor, lies die vorhandenen Dateien nach
`references/security-knowledge.md`. Fehlt der Ordner oder eine einzelne Datei,
läuft das normale Diff-Review ohne dieses Wissen weiter. Beziehe die Angaben
auf `git.changed_files` und den tatsächlichen Diff, einschließlich umbenannter
Dateien und neuer Aufrufpfade:

1. Berührt die Änderung eine Vertrauensgrenze, einen kritischen Wert oder eine
   heikle Stelle aus `threat-model.md`? Verfolge den betroffenen Datenfluss und
   prüfe, ob die beschriebene Schutzmaßnahme noch greift.
2. Vergleiche passende Einträge aus `history.jsonl` mit dem heutigen Code und
   dem historischen Fix. Melde eine Regression nur, wenn der Diff die frühere
   Fehlerursache tatsächlich zurückbringt; nenne Fix-Commit und aktuelle
   Codezeile als Beleg.
3. Vergleiche Funde aus der lokalen `findings.jsonl` anhand von Fingerabdruck,
   Pfad und Ursache. `offen`, `bedingt` und `erledigt` sind Prüfhinweise, keine automatischen
   Befunde. Bei `verworfen` prüfe die Begründung gegen den aktuellen Code:
   Trifft sie noch zu, melde denselben Fehlalarm nicht erneut. Bei geändertem
   Datenfluss oder entfallener Schutzmaßnahme prüfe den Fund neu.

Melde einen belegten Fehler unter der passenden Achse mit deren Regel-ID
`review/A<achse>` und der Severity nach den obigen Regeln; dieselbe Ursache
zählt nur einmal. Eine bloße Berührung einer heiklen Stelle ist noch kein
Befund. Funddetails aus `findings.jsonl` gehören nicht in versionierte Dateien.

## Achse 1 — Anforderungsdeckung

Die häufigste Art, wie KI-generierter Code scheitert: Er ist sauber, grün und
setzt die Aufgabe trotzdem nur zur Hälfte um.

Du brauchst dafür die ursprüngliche Aufgabe. Quellen, in dieser Reihenfolge:

1. **Der Auftrag in der Konversation.** Sagt er ausdrücklich, dass es keine
   Anforderung gibt, ist die Achse `N/A` — auch dann, wenn du selbst eine
   Quelle findest. Die Ansage des Auftraggebers schlägt deinen Fund.
2. **Ein Ticket** (Vikunja, Redmine, GitLab-Issue).
3. **Eine Spezifikation** unter `docs/`.
4. **Die Commit-Nachricht** — aber nur als *schwache* Quelle. Sie beschreibt,
   was der Autor zu tun glaubte, nicht, was verlangt war. Prüfst du gegen sie,
   nenne das Ergebnis im Report **„Konsistenzprüfung gegen die
   Commit-Nachricht"** und ausdrücklich nicht Anforderungsdeckung. Ein
   Widerspruch zwischen Commit-Aussage und Code ist trotzdem ein Befund, meist
   `MEDIUM`.

Sagt der Auftrag ausdrücklich, dass es keine Anforderung gibt, ist die Achse
`not_applicable`. Findest du schlicht keine Quelle, ist sie `needs_context` —
behaupte niemals Deckung gegen eine Anforderung, die du dir selbst
zusammengereimt hast. Eine Konsistenzprüfung gegen die Commit-Nachricht darf
trotzdem Befunde liefern; der Status bleibt `needs_context`.

Zerlege die Anforderung in einzelne, prüfbare Aussagen und belege jede am Code:

```
✓ Nutzer kann eine Datei hochladen        UploadController.php:44
✓ Nur PDF erlaubt                          UploadType.php:31 (MimeTypes-Constraint)
✓ Maximal 10 MB                            UploadType.php:34
✗ Fehlerfall wird protokolliert            kein Beleg gefunden
✗ Audit-Log-Eintrag                        kein Beleg gefunden
```

Eine unbelegte Anforderung ist `HIGH`, wenn sie im Auftrag ausdrücklich stand.

## Achse 2 — Erfundene Symbole

Ein lokales Modell erfindet unter Druck Dinge, die plausibel klingen. Das ist
der teuerste Fehler, weil er oft erst zur Laufzeit auffällt.

Prüfe jedes im Diff **neu verwendete** Symbol gegen seine Quelle:

| Was | Wogegen belegen |
|---|---|
| Service, per Autowiring injiziert | Klasse existiert; `make -n` oder `config/services.yaml` |
| Aufgerufene Methode | Deklaration in Klasse, Elternklasse oder Trait |
| Composer-Paket | steht in `composer.json` **und** `composer.lock` |
| ENV-Variable | `.env`, `.env.dist` oder `config/` — sonst fällt sie still auf einen Default zurück |
| Config-Key / Parameter | `config/**/*.yaml` |
| Twig-Filter/-Funktion | Extension im Projekt oder Symfony-Standard |
| Route-Name in `generateUrl()` | eine `#[Route(name: ...)]` im Projekt |

Belege heißt: Datei und Zeile nennen können. „Sieht üblich aus" ist kein Beleg.

**Gegen die installierte Version prüfen, nicht gegen das Gedächtnis.** Ein
Modell kennt eine API oft aus einer anderen Major-Version: `Connection::fetchAll()`
gibt es seit doctrine/dbal 3 nicht mehr, und `protected static $defaultName` für
Konsolen-Befehle ist seit symfony/console 6.1 veraltet (dort `#[AsCommand]`).
Für jede neu verwendete
Methode oder Option eines Pakets:

1. Version aus `composer.lock` lesen (`packages[].version`).
2. Die Deklaration in `vendor/<paket>/` suchen — Methode, Option oder
   Konstante muss dort existieren. `@deprecated` im Docblock ist ein Befund
   `MEDIUM`, eine fehlende Methode `HIGH`.
3. Fehlt `vendor/` (nicht installiert), ist **diese Teilprüfung**
   `needs_context` — nicht „gegeben“. Die übrigen Teile der Achse (Services,
   ENV, Paketdeklaration) laufen trotzdem, und der Achsenstatus richtet sich
   nach ihnen.
4. Ohne `vendor/` darfst du einen dir bekannten Bruch nicht als belegt melden.
   Er steht als `LOW` mit „Vermutung“ im Titel und dem Auftrag „nach
   `composer install` erneut prüfen“. Belegt wird er erst am Code in `vendor/`.
5. Ein `composer.lock` ohne `content-hash` hat nicht Composer erzeugt; die
   Versionen darin sind nicht belastbar → `needs_context`.

Nenne im belegten Befund die Version und die Fundstelle: „`fetchAll()` existiert
in doctrine/dbal 3.10.5 nicht — `vendor/doctrine/dbal/src/Connection.php`
deklariert nur `fetchAllAssociative()` u. a.“.

Eine erfundene ENV-Variable ist besonders heimtückisch — sie stürzt nicht ab,
sondern nimmt still den Vorgabewert. Das ist mindestens `HIGH`.

Unterscheide **erfunden** und **nicht deklariert**: Eine Klasse, die es in keinem
Paket gibt, ist erfunden (`HIGH`). Eine echte Klasse aus einem Paket, das nur
nicht in `composer.json` steht, ist nicht deklariert — ebenfalls `HIGH`, weil
die Anwendung nach `composer install` nicht startet, aber mit dem Hinweis auf
das fehlende Paket statt auf eine erfundene API.

## Achse 3 — Autorisierung

Statische Analyse sieht, **ob** geprüft wird, nicht **was**. Der klassische
Fehler sieht so aus:

```php
#[Route('/kunde/{id}')]
#[IsGranted('ROLE_USER')]
public function show(Customer $customer): Response
```

Geprüft wird, dass jemand eingeloggt ist. Nicht geprüft wird, ob **dieser**
Nutzer **diesen** Kunden sehen darf. Jede neue oder geänderte Route mit einem
Parameter, der auf einen Datensatz zeigt, wird gegen diese Frage geprüft.

Weitere Stellen: Massenoperationen ohne Mandantenfilter, Repository-Methoden
ohne Einschränkung auf den Besitzer, API-Endpunkte, die eine ID direkt aus dem
Request nehmen. Fehlende Objektberechtigung ist `HIGH`, bei Kundendaten `BLOCKER`.

## Achse 4 — Datenbank und Migration

Wenn der Diff auf die Datenbank zugreift: Entities, Repositories,
Migrationen — aber auch rohes SQL über DBAL, `createNativeQuery` oder DQL in
Controllern und Services. Neue Tabellen, Spalten und Filter im rohen SQL
brauchen denselben Beleg (Mapping oder Migration) wie eine Entity-Änderung.

1. **Entity geändert, aber keine Migration im Diff?** → `HIGH`.
2. **Migration nicht umkehrbar** (`down()` leer oder wirft) → `HIGH`.
3. **`NOT NULL`-Spalte ohne Default auf eine bestehende Tabelle** → unter
   PostgreSQL `BLOCKER`, das Deployment scheitert, sobald Zeilen existieren.
   MySQL/MariaDB füllen still einen impliziten Wert (`0`, `''`) ein → `MEDIUM`,
   wenn dieser Wert fachlich falsch ist (etwa ein Status oder eine Menge).
   Das Script (`migrations`) meldet den Fall bereits; hier bewertest du nur die
   fachliche Folge.
4. **Fehlender Index** auf einer Spalte, die neu in `WHERE`, `JOIN` oder
   `ORDER BY` auftaucht → `MEDIUM`.
5. **N+1**: eine Schleife über eine Collection, die je Durchlauf einen
   Lazy-Load auslöst. Beleg ist die Schleife plus der fehlende `JOIN`/`fetch` →
   `MEDIUM`, in einer Liste ohne Obergrenze `HIGH`.
6. **Datenverändernde Migration**: `DELETE`, `DROP COLUMN`/`DROP TABLE` oder ein
   `UPDATE`, das Werte überschreibt, ohne dass `down()` sie wiederherstellen kann
   (der alte Wert ist danach weg) → `BLOCKER`, wenn kein Backup-Hinweis dabei ist.
   Ein `UPDATE`, das `down()` exakt umkehrt (etwa ein Statuswechsel zwischen zwei
   festen Werten), ist höchstens `LOW` („Backup vor dem Deploy trotzdem ratsam“).
   Prüfe außerdem, **welche Zeilen** ein `UPDATE` trifft: Ändert es Daten, die
   fachlich unveränderlich sein sollen (unterschriebene Verträge, versandte
   Rechnungen, abgeschlossene Buchungen), ist das `HIGH` — unabhängig von `down()`.

## Achse 5 — Architektur

Siehe `architecture.md`. Hier gilt zusätzlich: Bewerte nur den Diff, und nur
gegen Regeln, die im Projekt tatsächlich niedergeschrieben sind — `CLAUDE.md`,
`AGENTS.md`, `docs/`, `deptrac.yaml`. Eine Regel, die nur du für richtig hältst,
ist ein Vorschlag mit Severity `LOW`, kein Verstoß.

## Achse 6 — Mandantentrennung

Nur wenn das Profil Mandanten nennt oder der Code sie erkennen lässt (siehe
`project-profile.md`). Ein Datenleck zwischen Mandanten ist bei Kundendaten
immer `BLOCKER`.

Prüfe jeden neuen oder geänderten Lese- und Schreibpfad:

1. **Woher kommt der Mandant?** Er muss aus der verifizierten Identität folgen
   (angemeldeter Nutzer, geprüftes Token), nie aus einem Request-Parameter,
   Header, Formularfeld oder einer Subdomain, die der Nutzer frei wählen kann,
   ohne dass seine Zugehörigkeit geprüft wird.
2. **Greift die Isolation überall?** Ein zentraler Doctrine-Filter schützt DQL
   und Repositories — aber nicht rohes SQL über DBAL, nicht Exporte, Reports,
   Suchindizes, Caches, Dateiablagen und nicht Konsolen-Befehle, in denen der
   Filter oft gar nicht aktiv ist. Jede Abfrage außerhalb des zentralen Wegs
   braucht den Mandanten ausdrücklich im `WHERE`.
3. **Worker und Befehle:** Setzt ein Message-Handler oder Command den
   Mandantenkontext, muss er ihn nach dem Auftrag zurücksetzen. Sonst läuft der
   nächste Auftrag im Kontext des vorigen Mandanten.
4. **Schreiben mit fremden Referenzen:** Nimmt ein Formular oder eine API eine
   ID an (Kategorie, Kunde, Datei), muss geprüft werden, dass der referenzierte
   Datensatz zum selben Mandanten gehört. Sonst hängt man fremde Daten an.
5. **Caches:** Enthält ein Cache-Schlüssel Daten eines Mandanten, gehört der
   Mandant in den Schlüssel.

Beleg ist immer der konkrete Pfad, auf dem ein Nutzer von Mandant A Daten von
Mandant B sieht oder ändert — nicht die bloße Abwesenheit eines Filters.

## Achse 7 — Injection und Mass Assignment

Nur für Code im Diff, der Eingaben verarbeitet: Controller, Formulare,
Deserializer, API-Plattform-Ressourcen, Konsolen-Befehle, Message-Handler.
`app-static` meldet Muster (SQL mit Variable, `exec`), kann aber nicht
entscheiden, ob der Wert wirklich aus einer Eingabe stammt. Das tust du.

Verfolge jeden Wert rückwärts bis zu seiner Quelle. Stammt er aus Request,
Formular, Header, Cookie, Datei, Webhook oder einer externen API, gilt er als
unvertrauenswürdig:

| Ziel | Befund, wenn … | Severity |
|---|---|---|
| SQL, DQL | der Wert eingesetzt statt gebunden wird; auch `ORDER BY`/Spaltennamen aus Eingaben ohne Positivliste | `BLOCKER` |
| Shell | der Wert in `exec`, `shell_exec`, `Process::fromShellCommandline` landet, ohne als Argumentliste übergeben zu werden | `BLOCKER` |
| HTTP-Aufruf | die Ziel-URL oder der Host aus der Eingabe stammt, ohne Positivliste (SSRF auf interne Dienste, Metadaten-Endpunkte) | `HIGH` |
| Dateisystem | ein vom Nutzer gelieferter Dateiname Pfadbestandteil wird (`../`) | `HIGH` |
| Weiterleitung | eine Ziel-URL aus der Eingabe kommt (Open Redirect) | `MEDIUM` |
| HTML-/JS-Ausgabe (XSS) | ein Eingabewert ohne kontextgerechtes Escaping in der Antwort landet: `|raw`, `Markup`, `echo`, String-HTML, `<script>`, `on*`-/`href`-/`src`-/`style`-Attribute, `v-html`/`innerHTML` oder `javascript:`-URLs in `href` | `HIGH`; bei Admin-/Kundendaten-Kontext `BLOCKER` |
| Klar typisierter Parameter | Limit, Seite, Sortierung, ID oder Enum ohne Validierung oder Positivliste verwendet wird | `MEDIUM` |

Validierung mit einer Positivliste pro Feld und Output-Escaping sind zwei getrennte
Schutzschichten. Sperrlisten für `<script` oder `onerror` schützen nicht vor XSS.
Bei XSS belege zusätzlich, wer den Inhalt schreiben kann, wer ihn in welchem
HTML-/JS-Kontext sieht und ob dieser Nutzer die Ausgabe tatsächlich erreicht.
Ein nur vom Admin gepflegter Wert im eigenen Admin-Browser ist ohne weiteren
Angriffsweg kein fremdauslösbares XSS. Bei Limit, Seite, Sortierung, ID und
Enum belege die Wirkung der fehlenden Validierung; ein bloßer Fehlerstatus oder
ein höherer Ressourcenverbrauch wird nicht als Injection hochgestuft.

**Mass Assignment:** Ein Formular, das direkt an eine Entity gebunden ist, oder
ein Deserializer ohne Gruppen darf keine Felder beschreibbar machen, die der
Nutzer nicht setzen darf: Rollen, `isAdmin`, Besitzer, Mandant, Preis, Status,
Freigabe. Prüfe bei jedem neuen Feld im FormType und bei jeder neuen
Deserialisierung, welche Felder beschreibbar sind. Ein beschreibbares Rechte- oder
Besitzerfeld ist `BLOCKER`, ein beschreibbarer Preis oder Status `HIGH`.

## Achse 8 — Datenabfluss

Nur für Code im Diff, der Antworten, Serialisierung, Logs oder Fehlermeldungen
berührt.

1. **Entities als Antwort:** `$this->json($entity)`, `serialize($entity)` oder
   eine API-Ressource ohne Serializer-Gruppen gibt alle Felder heraus —
   Passwort-Hash, Tokens, interne Notizen, Relationen zu anderen Nutzern.
   Nachgewiesener Abfluss eines vertraulichen Felds ist `HIGH`, bei Passwort-Hash
   oder Token `BLOCKER`.
2. **Logs:** Passwörter, Tokens, API-Schlüssel, vollständige Request- oder
   Response-Bodies von Zahlungs- und Auth-Aufrufen gehören nicht ins Log. Auch
   nicht auf `debug`. `HIGH`.
3. **Fehlermeldungen:** Exception-Texte, SQL, Pfade oder Konfigurationswerte in
   Antworten an Nutzer. `MEDIUM`, mit Geheimnis `HIGH`.
4. **Öffentlicher Cache:** Eine Antwort mit personenbezogenen Daten darf nicht
   `public` oder mit `s-maxage` ausgeliefert werden. `BLOCKER`.

Beleg ist das konkrete Feld, das nach außen geht, und der Weg dorthin.

## Achse 9 — Integrationen und Wiederholungen

Nur für Code im Diff, der externe Dienste aufruft (HTTP-Clients, SDKs, Mail,
Zahlung, Versand), Webhooks annimmt oder Messenger-Handler enthält.

| Frage | Befund, wenn … | Severity |
|---|---|---|
| Zeitbudget | ein externer Aufruf ohne `timeout`/`max_duration` läuft (auch nicht über die Client-Konfiguration) | `MEDIUM` |
| Wiederholung | Retries unbegrenzt sind, ohne Backoff laufen oder auch bei 4xx wiederholen | `MEDIUM` |
| Schreibaufrufe | ein schreibender Aufruf (Zahlung, Bestellung, Mail) nach Timeout blind wiederholt wird, ohne Idempotenzschlüssel oder Abgleich | `HIGH`, bei Geld `BLOCKER` |
| Antwort | eine externe Antwort ungeprüft weiterverwendet wird (Struktur, Status, Pflichtfelder) | `MEDIUM`, führt es zu falschen Zahlungs- oder Bestandsdaten `HIGH` |
| Webhook | die Signatur nicht **vor** der fachlichen Verarbeitung geprüft wird | `HIGH` |
| Doppelte Zustellung | ein Webhook oder eine Nachricht bei zweiter Zustellung doppelt wirkt (zweite Buchung, zweite Mail) | `HIGH` |
| Nebeneffekte im Handler | ein Messenger-Handler erst schreibt und dann scheitert, sodass der Retry den Nebeneffekt wiederholt | `HIGH` |

Zeitbudget und Wiederholung betreffen **ausgehende** Aufrufe. Für eingehende
Webhooks gelten Signatur, Payload-Prüfung und doppelte Zustellung. Eine fehlende
Signatur, über die Fremde fachliche Zustände ändern können (Bestellung auf
„bezahlt“), ist wie fehlende Autorisierung zu werten: bei Kundendaten oder Geld
`BLOCKER`.

Beleg ist der konkrete Ablauf: „Webhook `payment.succeeded` bucht in
`PaymentWebhookController.php:52`, ohne zu prüfen, ob die Zahlungs-ID schon
verbucht ist — Stripe stellt Webhooks mindestens einmal zu.“

## Achse 10 — Fehlerbehandlung

Für jeden neuen oder geänderten `try`/`catch`, jedes neue `return` im Fehlerpfad
und jeden neuen Fallback.

1. **Fehler als Erfolg:** Ein Fehlerpfad gibt `true`, `[]`, `null` oder HTTP 200
   zurück, obwohl die Aktion nicht stattfand. `HIGH`.
2. **Zu breites Fangen:** `catch (\Throwable)` bzw. `catch (\Exception)` ohne
   erkennbare Strategie (weder protokolliert noch umgewandelt noch weitergeworfen).
   `MEDIUM`, im Zahlungs- oder Datenpfad `HIGH`.
3. **Ursache verloren:** Beim Umverpacken fehlt die ursprüngliche Exception als
   `previous`. `LOW`.
4. **Stiller Fallback:** Ein Standardwert ersetzt einen fehlgeschlagenen Wert so,
   dass Datenverlust oder falsche Ergebnisse unbemerkt bleiben (leerer Preis,
   Standardmandant, heutige statt gelieferter Datum). `HIGH`.
5. **Aufräumen:** Ressourcen (Dateien, Locks, temporäre Daten) werden im
   Fehlerfall nicht freigegeben — kein `finally`. `MEDIUM`. Fehlende
   Transaktionen und `rollback()` gehören zu Achse 11.

Treffen „Fehler als Erfolg“ und „zu breites Fangen“ dieselbe Stelle, ist das ein
Befund.

Das Script meldet leere `catch`-Blöcke (`gate-integrity/G8`) und verschluckte Fehler
(`error-visibility`: echo/die, Stacktrace an den Client, generischer Fang ohne
Weiterwerfen/Sentry/Log) bereits. Hier bewertest du die Strategie: Ist die
Reaktion fachlich richtig? Erreicht ein „protokollierter“ Fehler wirklich jemanden –
ist der Logger-Kanal an Sentry/Bugsink angeschlossen (E4 im Script)?

## Achse 11 — Nebenläufigkeit und Datenintegrität

Nur bei Diffs, die Schreibpfade berühren: Speichern, Zählen, Reservieren,
Buchen, eindeutige Nummern vergeben.

1. **Eindeutigkeit per SELECT:** „Gibt es das schon? Sonst anlegen“ ohne
   Unique-Constraint in der Datenbank. Zwei gleichzeitige Requests legen beide an.
   `HIGH`.
2. **Lost Update:** Lesen, im Code ändern, zurückschreiben (Lagerbestand,
   Guthaben, Zähler) ohne Versionierung (`#[ORM\Version]`), Sperre
   (`PESSIMISTIC_WRITE`) oder atomares `UPDATE … SET x = x - 1`. `HIGH`, bei Geld
   oder Bestand `BLOCKER`.
3. **Invarianten nur im Code:** Eine Regel wie „Nummer eindeutig“ oder „nie
   leer“ steht nur in der Validierung, nicht als Constraint bzw. `NOT NULL`.
   `MEDIUM`.
4. **Transaktionsgrenzen:** Zusammengehörige Schreibvorgänge liegen nicht in
   einer Transaktion, oder in einer Transaktion steckt ein langsamer externer
   Aufruf. `MEDIUM`.
5. **Doppelklick:** Ein Formular oder Endpunkt, der bei doppeltem Absenden durch
   einen Nutzer doppelt wirkt (zweite Bestellung). `MEDIUM`. Doppelte Zustellung
   durch einen externen Dienst gehört zu Achse 9.

Lost Update und eine Invariante, die nur im Code steht („Bestand nie negativ“),
sind beim selben Wert ein Befund.

Beleg ist der Ablauf mit zwei gleichzeitigen Requests, nicht die bloße
Abwesenheit eines Locks.

## Achse 12 — Design nach Apple HIG (nur Hinweise)

Bei `projekt_art: intern` oder einem gültigen `apple-design`-Eintrag in
`checks_aus` entfällt diese Achse. Im Report steht „im Projekt abgeschaltet:
<grund>“; ein ausdrücklicher Eintrag hat Vorrang vor `projekt_art: intern`.
`dateien_aus` gilt für alle Review-Achsen: Ausgeschlossene Dateien nicht
prüfen und die übersprungenen Pfade mit Grund im Report erwähnen.

Diese Achse läuft, wenn der Diff UI-Dateien berührt: Web, Swift, Flutter,
React Native, Electron oder Tauri. Ist `apple-design` unter
`~/.claude/skills/apple-design`, `~/.config/opencode/skills/apple-design` oder
über das Skill-Werkzeug verfügbar, folge dessen `SKILL.md`: Lade immer
`accessibility.md`, `layout.md`, `typography.md`, `color.md` und die passende
Plattformseite (`designing-for-ios.md` oder `designing-for-macos.md`). Ergänze
je nach Diff passende Seiten aus der Tabelle im Skill; insgesamt höchstens
ungefähr zehn Dateien. Für Web, Vue und Twig ist `references/cross-platform.md`
nicht nötig. Dort gelten HIG-Vorgaben als Designprinzipien: Kontrast,
Touch-Ziele ≥ 44 pt, Typografie, Dark Mode, Bewegung und Fokus.

Nimm `WARN`-Befunde von `apple-design` aus `docs/.guard/results.json` als
Ausgangspunkt und bestätige sie am Code. Zitiere `datei.md › Abschnitt`.
Ein Befund trägt `review/A12`, Severity **immer LOW** und die Kennzeichnung
„Hinweis (Apple HIG)“. Diese Achse erzeugt nie BLOCKER, HIGH oder MEDIUM
und ändert das Verdikt nie. Formuliere keine Geschmacksurteile ohne HIG-Fundstelle;
eigene Einschätzungen kennzeichnest du ausdrücklich als solche.

Fehlt der Skill, weise die Achse als „nicht geprüft — Skill apple-design nicht
installiert“ aus. Das Verdikt bleibt davon unberührt.

## Achse 13 — Verbraucherschutz bei Online-Bestellungen

Prüfe diese Achse bei **jedem Review des aktuellen Projektstands**, auch wenn
der Diff die Bestellstrecke nicht berührt. Sie ist eine bewusste Ausnahme von
der Diff-Regel und vom Vorbestandsausschluss. Lies Checkout, Tarif-/Paketbuchung,
Zahlungsanbindung (etwa Stripe/PayPal und Webhooks), Vertragsseiten,
Kündigungs- und Widerrufswege, Mailversand sowie AGB und Widerrufsbelehrung.
Eine fehlende Funktion belegst du mit der Fundstelle der Bestellstrecke und
den geprüften Routen/Templates; bloßes Fehlen eines Wortes reicht nicht.

**Auslöser:** Verbraucher können über eine Online-Benutzeroberfläche selbst
einen entgeltlichen Vertrag buchen. Prüfe die tatsächliche Zielgruppe am
Bestellformular und an Zugangsbeschränkungen: fehlender Firmenname-/USt-ID-Zwang
oder eine Privatperson-Auswahl sind B2C-Indizien. Ein Zahlungs-Webhook allein
beweist keinen Verbraucher-Checkout. Ist B2C gegenüber B2B nach Code und
Vertragsunterlagen unklar, melde eine konkrete offene Prüffrage als `LOW`/
`WARN`, keinen BLOCKER. Bei nachweislich reinem B2B ist die Achse `N/A`.
Prüfe gesetzliche Ausnahmen (etwa Finanzdienstleistungen oder gesetzlich
strengere Kündigungsform) vor einem Befund.

| Regel-ID | Prüffrage und Rechtsgrundlage |
|---|---|
| `review/A13/312k` | Bei entgeltlichem Dauerschuldverhältnis/Abo: [§ 312k BGB](https://www.gesetze-im-internet.de/bgb/__312k.html). Ständig verfügbare, unmittelbar und leicht zugängliche Schaltfläche „Verträge hier kündigen“ (oder gleich eindeutig), **ohne Login-Zwang**; unmittelbar folgende Bestätigungsseite für ordentliche/außerordentliche Kündigung und gegebenenfalls Grund, eindeutige Identifizierung, Vertrag, gewünschten Beendigungszeitpunkt und elektronischen Bestätigungskanal; Schaltfläche „jetzt kündigen“; speicherbare Erklärung mit Datum/Uhrzeit; sofortige elektronische Bestätigung in Textform mit Inhalt, Zugangsdatum/-uhrzeit und Beendigungszeitpunkt. Die Schaltfläche darf nicht nur im Kundenkonto liegen. |
| `review/A13/356a` | Bei online geschlossenen Fernabsatzverträgen mit Widerrufsrecht: [§ 356a BGB](https://www.gesetze-im-internet.de/bgb/__356a.html), seit 19.06.2026. Während der Widerrufsfrist ständig verfügbare, hervorgehobene, leicht zugängliche Funktion „Vertrag widerrufen“ (oder gleich eindeutig); Name, Vertragsidentifikation/Vertragsteil und elektronischer Bestätigungskanal; zweiter Schritt „Widerruf bestätigen“; unverzügliche Eingangsbestätigung auf dauerhaftem Datenträger mit Inhalt, Datum und Uhrzeit. Fristwahrend ist das Absenden über die Funktion. |
| `review/A13/312j` | Bei entgeltlichem Verbraucher-Checkout: [§ 312j Abs. 3 BGB](https://www.gesetze-im-internet.de/bgb/__312j.html). Die **abschließende** Bestellschaltfläche muss ausschließlich „zahlungspflichtig bestellen“ oder gleich eindeutig beschriftet sein. „Buchen“, „Weiter“ und „Absenden“ allein reichen nicht. Prüfe den letzten Schritt, nicht einen vorgelagerten Tarif-Link. |
| `review/A13/terms` | Gleiche Kündigungsfrist und -form in AGB und wirksamem Code; Widerrufsbelehrung nennt bei bestehender Pflicht die Widerrufsfunktion (siehe [Art. 246a § 1 Abs. 2 EGBGB](https://www.gesetze-im-internet.de/bgbeg/art_246a__1.html)); versprochene Bestätigungsmails haben einen nachweisbaren Versandpfad. Widersprüche mit Vertragsunterlagen und fehlende zugesagte Bestätigungen sind eigene Befunde. |

Jeder belegte Verstoß ist `BLOCKER` wegen Abmahn- und Vertragsrisiko, auch ohne
Änderung an der Bestellstrecke. Nenne Regel-ID, Paragraf, Datei und Zeile sowie
die geprüften Gegenstellen. § 312k gilt nur für Dauerschuldverhältnisse; § 356a
nur, wenn ein Widerrufsrecht besteht. Behaupte keine fehlende Mail allein aus
einem fehlenden Template, sondern verfolge den Versandpfad. Fasse Teilfehler
derselben gesetzlichen Funktion zusammen; unterschiedliche Pflichten bleiben
getrennte Befunde.

**Befristete Projektausnahme:** Lies `docs/code-guard-ausnahmen.md` des geprüften
Projekts. Ein Eintrag gilt nur für den genannten Paragrafen und nur, wenn er
eine Behebungsticketnummer (`#` plus Ziffern) und ein gültiges Ablaufdatum im
Format `JJJJ-MM-TT` enthält. Bis einschließlich dieses Tages wird der zugehörige
Befund als `LOW`/`WARN` mit Ticketnummer, Ablaufdatum und ursprünglichem
BLOCKER-Grund berichtet; er zählt nicht gegen die BLOCKER-Schwelle. Ab dem
Folgetag oder bei fehlender/ungültiger Angabe bleibt er `BLOCKER`. Die Ausnahme
gilt nicht pauschal für andere Paragrafen oder AGB-Widersprüche. Der Auditor
bestätigt vor Anwendung, dass der Eintrag zur aktuellen Fundstelle passt.
Allgemeine Review-Ausnahmen in `.ai/guard-profile.yml` und
`Guard-Ausnahme:`-Commit-Zeilen senken Befunde dieser Achse nicht ab.

## Was du nicht tust

- Keine Stilmeinung ohne Regel im Projekt.
- Keine Befunde zu Code, den der Diff nicht anfasst — Altlasten gehören in den
  Abschnitt „Vorbestand", nicht in die Blockerliste. Achse 13 ist die
  ausdrücklich geregelte Ausnahme.
- Kein Nacherzählen der Werkzeugausgaben. Das Script hat sie schon protokolliert;
  du verweist auf `docs/.guard/logs/<check>.log`.
- Keine Severity nach Gefühl. Die Stufen stehen in `guard-policy.yml`.
