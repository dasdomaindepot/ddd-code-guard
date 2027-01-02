# ddd-code-guard

**Deterministic quality gates plus a semantic review for PHP/Symfony and Vue
projects — built for [Claude Code](https://claude.com/claude-code) and
[opencode](https://opencode.ai).**

[English](#english) · [Deutsch](#deutsch)

---

## English

### What it is

AI coding agents are fast, and they are confidently wrong about whether their
own work passes. `ddd-code-guard` takes that judgement away from the model:

1. **`code-guard`** — a plain Bash script (zero tokens). It detects which checks
   a project has, runs all of them in a fixed order and writes a
   machine-readable verdict to `docs/.guard/results.json`, plus one log per
   check. The exit code is the verdict.
2. **The `code-quality` skill and agent** — a read-only auditor that runs the
   script, then reviews the diff on the axes no tool covers: does it meet the
   requirement, does it invent services or ENV variables, is authorization
   enforced at object level, are migrations risky, and — where the project
   profile `.ai/guard-profile.yml` says so — tenant isolation, injection and
   mass assignment, and data leaking through responses or logs. Result:
   `docs/quality-report.md`, written so a coding agent can work through it.

The auditor **never changes project code**. Its only write target is the
report.

### Checks

`code-guard` discovers what exists and reports everything else as `MISSING`
rather than improvising:

| ID | What | Source |
|---|---|---|
| `composer-validate`, `composer-audit` | Composer metadata, known vulnerabilities | `composer` in the `php` container |
| `phpstan`, `phpcs`, `deptrac`, `lint` | Static analysis, coding standard, architecture rules, linters | `make` targets |
| `test`, `coverage`, `infection`, `e2e` | Tests, coverage, mutation testing, end-to-end | `make` targets |
| `versions` | PHP (Dockerfile) and Symfony (`composer.lock`) against endoflife.date: out of security support is a finding, end of support within 6 months a hint; cached for 7 days, no network is never red; `composer outdated --direct --major-only` in the running container as hints | `bin/check-versions` (blocking, python3) |
| `npm-audit` | Dependency audit including dev dependencies. High and critical findings fail, moderate findings warn. | Every `package-lock.json` outside `node_modules/`; in Git projects also outside git-ignored folders |
| `npm-lint`, `npm-typecheck`, `npm-test`, `npm-build` | Frontend | `package.json` scripts |
| `web-hardening` | Security headers including opt-in CSP guidance, robots.txt, sitemap, compression, cache headers of the running local instance | `bin/check-web-hardening` (blocking, with temporary host exceptions pending header rollout) |
| `apple-design` | Statische Apple-HIG-Muster in Web- und App-Code; alle Befunde bleiben dauerhaft Hinweise. Optionaler Vertiefungs-Skill: [dickwu/apple-design-skill](https://github.com/dickwu/apple-design-skill). Das semantische Review prüft UI-Diffs ergänzend auf Achse 12. | `bin/check-apple-design` (advisory, python3) |
| `verbraucherschutz` | Detects checkout signals in dependencies, routes and templates, then searches templates for labels related to §§ 312k, 356a and 312j(3) BGB. Missing labels are warnings for semantic review axis 13. Project exceptions and a justified B2B opt-out use `docs/code-guard-ausnahmen.md`. | `bin/check-verbraucherschutz` (advisory, python3) |
| `app-static` | S11 meldet neue zustandsändernde Controller-Routen ohne `methods` als Befund. H2 meldet neues `app.flashes|raw`, H11 neue HTML-Sinks mit `data-*`-Werten als Befund; Bestand bleibt Hinweis. H13 weist auf öffentliche Token-Routen mit Datensatzsuche hin. | `bin/check-app-static` (Befunde und Hinweise; python3 + PyYAML) |
| `url-sinks` | Dynamische `href`-/`src`-Ausgaben in Twig und Vue sowie Symfony-Weiterleitungsziele ohne erkennbare Prüfung. | `bin/check-url-sinks` (Hinweise, python3) |
| `house-rules` | Rules learned in operation, no running instance. R1: phpcs ruleset that does not fit phpcs 4 (`exclude-pattern type="relative"` silently ignored, comma-separated array properties, Slevomat sniffs without `slevomat/coding-standard` installed); R2: no unescaped `$NAME` in `.env` values (Docker Compose interpolates and truncates silently); R3: `ENV TZ=Europe/Berlin` in the PHP Dockerfile plus a matching `date.timezone`; R4: `trusted_proxies` behind a reverse proxy plus nginx `real_ip_header` (no fixed CIDR/`private_ranges`, no `%env(default::…)%`, no `x-forwarded-host`/`-prefix`); R5: GitLab deploy jobs whose `needs` skip the test jobs; R6: `composer.lock` tracked and the Composer platform matching the Dockerfile PHP version; R7: Messenger `failure_transport` (finding), `max_retries` and worker limits (hints); R8: cron commands without a lock (hint); R9: `DATABASE_URL` as `root` in production files (finding); R10: compose services without healthcheck, upload directories without a volume (hints); R11: German form of address in UI text against the [project profile](claude/skills/code-quality/references/project-profile.md#anrede-in-oberflächentexten), also without Composer | `bin/check-house-rules` (blocking, python3) |
| `symfony-lint` | Read-only Symfony self-checks in the running `php` container: `lint:container`, `lint:twig`, `lint:yaml --parse-tags`, Doctrine mapping, and schema drift when all migrations are applied (entity changed without a migration); pending local migrations are a hint | `bin/check-symfony-lint` (blocking, python3, running container) |
| `third-party` | Running local instance: no request to a foreign host on first page view – every foreign host is a finding (scripts, stylesheets, fonts, preconnect/preload, iframes, images incl. `srcset`, media, CSS `@import`/`url()`), not just known providers; a consent tool does not soften it and directly embedded `youtube-nocookie.com` counts too; embeds must load on click (placeholder with `data-src`); own subdomains count as own; per-host exceptions with a reason in `.ai/guard-profile.yml` (`externe_quellen`) | `bin/check-third-party` (blocking, python3) |
| `commit-message` | Checks the latest Git commit for ticket references, clearly English wording and known German words written with umlaut substitutes. Enable it with [`commit_ticketnummer` in the project profile](claude/skills/code-quality/references/project-profile.md#commit-nachrichten). | `bin/check-commit-message` (blocking when enabled, Python 3 + PyYAML for profiles) |
| `gate-integrity` | Diff against the base: lowered PHPStan level, more `ignoreErrors`/`excludePaths`, new baseline entries, weaker phpcs/PHPUnit config, new `@phpstan-ignore`/`phpcs:ignore`/`markTestSkipped`, `allow_failure` or a removed check job in `.gitlab-ci.yml`, `\|\| true` in Make recipes, new empty `catch` blocks; placeholders (`TODO`, `example.com`) are hints. Checks `CHANGELOG.md`, `docs/quality-report.md` and files under `docs/.guard/` in the committed diff against the merge base. A `Guard-Ausnahme: <reason>` line downgrades findings that can be attributed solely to the commit containing the line. Later edits to the same file preserve the exception when the finding is still attributable to its original commit. Independent weakenings, ambiguous origins and local deviations remain blocking. G10 uses only the committed state. Unreadable or unparseable PHPCS XML remains a finding even with a Guard exception. | `bin/check-gate-integrity` (blocking, python3 + git) |
| `error-visibility` | `catch` blocks in `src/` whose errors never reach Sentry/Bugsink: `echo`/`die`/`var_dump` in a catch, stack trace/file/line in a response, generic catch (`\Throwable`, `\Exception`) without rethrow/`captureException`/`$logger->error()` in controllers; findings for new code only, existing code is a hint; project hint when `sentry/sentry-symfony` is installed but Monolog has no `type: sentry` handler; per-site exception via `// guard: erwartet – <reason>` | `bin/check-error-visibility` (blocking for new code, python3 + git) |
| `migrations` | Nur neue Migrationen: M1–M5 prüfen Entity-Abhängigkeiten, riskantes SQL und Umkehrbarkeit; M6 meldet Token- oder Hash-Ableitung aus `md5(id)` oder `uniqid()`. | `bin/check-migrations` (blockierend, python3 + git) |
| `secrets` | Nur versionierte Dateien: S1–S4 prüfen lokale Env-Dateien, gitleaks und Repo-Hygiene. S5 meldet neue feste String-Literale in `setPassword()` unter `src/`; S6 weist auf SQL-Dateien mit vielen `INSERT`s außerhalb von Fixtures hin. Bestehende S5-Treffer sind Hinweise; Geheimniswerte werden nie ausgegeben. | `bin/check-secrets` (blockierend, python3 + git) |
| `web-exposure` | Running local instance: no `.git`, `.env`, `composer.lock` or log files served (ASVS 13.4.1), unknown paths return 404 without stack trace, session cookies with Secure/HttpOnly/SameSite (ASVS 3.3.1), permanent http→https redirect, no CORS reflection with credentials | `bin/check-web-exposure` (blocking, python3) |
| `legal` | Outdated references in German legal pages (imprint, privacy policy, terms): TMG, RStV, TTDSG, EU ODR platform and repealed ODR Regulation 524/2013, Privacy Shield, Safe Harbor; every checked page links imprint and privacy policy; hints for BFSG accessibility statements, overlay widgets, and the § 356a BGB withdrawal function on shop, booking, or registration sites | `bin/check-legal` (advisory, python3) |
| `web-content` | HTML basics of the running local instance (home page plus sitemap URLs): `lang`, `<title>`, meta description, canonical, viewport without zoom lock, exactly one `<h1>`, `alt` on every image, no placeholder alt texts, links/buttons with an accessible name, labelled form fields, no duplicate ids, doctype, UTF-8 charset early, no mixed content, exactly one `<main>`, password fields usable by password managers, valid JSON-LD, unique titles and descriptions across pages; hints for missing skip link, heading jumps, missing `autocomplete`, title or description length outside 15–60 or 70–160 characters, missing `og:title`/`og:description`/`og:image`, and non-absolute `og:image` (SEO hints skip `noindex` pages; missing sitemap is already reported by `web-hardening`) | `bin/check-web-content` (blocking, python3) |
| `auth-policy` | Login lockout after failed attempts (`login_throttling` or own rate limiter, BSI ORP.4.A13) password minimum length from `guard-policy.yml` (default 12), including enabled Sulu password policies; direct `random_bytes` passwords (also with `bin2hex` or `base64_encode`), alone or after a user object such as `$user`, are exempt at 16 bytes or more; modern password hashers (no `plaintext`, `md5`, `sha1`, `sha256`/`sha512`, ASVS 11.4.2); `access_control` rules shadowed by an earlier, broader rule; password reset links valid for more than an hour or predictable reset tokens; hints for < 15 (NIST SP 800-63B-4), max < 64, missing `NotCompromisedPassword`, password change without the current password, SSO/OIDC | `bin/check-auth-policy` (blocking, python3 + PyYAML) |
| `form-protection` | Public POST forms (contact, registration, newsletter) of the running local instance need a honeypot or a captcha; honeypot-only is a hint recommending extra protection | `bin/check-form-protection` (blocking, python3) |
| `favicon` | Favicons of the running local instance: `/favicon.ico`, `<link rel="icon">`, every linked icon returns 200 with matching type and real size matching `sizes`, 180×180 apple-touch-icon, web manifest with 192×192 and 512×512 PNG icons; hints for missing SVG and maskable icons | `bin/check-favicon` (blocking, python3) |
| `web-resources` | Running local instance: broken internal links and images are findings; hints for images without `width`/`height`, images over 300 KB, JPEG/PNG without a WebP/AVIF alternative, external scripts without SRI or `async`/`defer`, redirect chains | `bin/check-web-resources` (blocking, python3) |
| (all web checks) | Before any web check the guard probes the local URL once; no 200 or a redirect to another host (a catch-all for stopped projects) marks all web checks `MISSING` with that reason | `bin/code-guard` |
| `browser-audit` | `--full` only: axe-core against WCAG 2.2 A/AA in real Chrome (contrast, ARIA, JavaScript-rendered content), with nonce-based CSP still enforced. Critical/serious block, the rest and all Lighthouse numbers (LCP, CLS, TBT, page weight) are hints | `bin/check-browser-audit` (blocking, node ≥ 22.19 + Chrome) |
| `first-impression` | `--full` only: blind vision review of the home page above the fold on desktop and mobile; checks whether visitors can identify the offer, audience and next action within 5–10 seconds. If the profile contains `angebot:`, compares the readings with the intended offer and suggests headline, subline and CTA. Screenshots: `docs/.guard/first-impression/`. Requires Chrome, Node and a configured vision API. | `bin/check-first-impression` (permanently advisory, python3) |
| `compose-runtime` | `--full` only: Compose build, service startup and Cron PATH checks after Compose, Dockerfile, Make or crontab changes | `bin/check-compose-runtime` (blocking, Python 3, Git, local Docker Engine ≥ 28 and Compose) |

Configure the vision API with `GUARD_VISION_URL` (base URL including `/v1`),
`GUARD_VISION_MODEL` (any vision-capable model), and `GUARD_VISION_KEY` if needed.
The same `KEY=VALUE` entries may be stored in
`${XDG_CONFIG_HOME:-~/.config}/ddd-code-guard/vision.env`; environment variables
take precedence. `projekt_art: intern` or `checks_aus` disables this check.

To fix favicon findings, `bin/favicon-generate <logo> [project] [--name …] [--color #rrggbb]` builds the full icon set into `public/` with [RealFaviconGenerator](https://realfavicongenerator.net/) (npm `realfavicon`, runs locally) and prints the `<link>` tags for your layout. It is a helper, not a check: it never overwrites existing files without `--force` and never edits templates.

Expensive checks (coverage, infection, e2e, build) only run with `--full`.

### Dynamische URL-Ziele

`code-guard --only url-sinks` prüft `href` und `src` mit Twig-Ausdrücken in
`templates/**/*.twig`, Vue-Bindungen mit `:` oder `v-bind:` unter `assets/`
und `src/` sowie das erste Zielargument von `redirect()`, `redirectToRoute()`
und `new RedirectResponse()` in PHP-Controllern unter `src/`. Controller
werden am Verzeichnis `Controller` oder am Dateinamen `*Controller.php` erkannt.
Der Check liest lokale Dateien und protokolliert Datei, Zeile und Ausgabestelle.
Sein Ergebnis ist ohne passende Dateien `MISSING`.

Die Heuristik erkennt feste relative Präfixe wie `/docs/`, wörtliche
Routennamen und Aufrufe von `path()`, `url()`, `asset()` oder
`$this->generateUrl()` mit festem ersten Argument. Bei einem bedingten Ziel
muss die positive Prüfung denselben Wert prüfen, den der Erfolgszweig
ausgibt. Erkannt werden literale HTTP(S)-Schema-Positivlisten und exakte
Host-Positivlisten mit `parse_url()` oder `new URL()` sowie eine Prüfung auf
das feste Präfix `http://` oder `https://`. Direkte Aufrufe von Helfern wie
`safeUrl()`, `validatedRedirectTarget()` und `requireLocalRedirect()`
gelten als geprüft, wenn der Helfer laut seinem Vertrag ein geprüftes
Ziel zurückgibt.

Der Check arbeitet mit Quelltextmustern und verfolgt weder Zuweisungen noch
Kontrollfluss über Ausdrücke hinweg. Damit können vorher sicher validierte
Werte einen Hinweis erhalten. Die Implementierung von Helfern und die
Laufzeitsemantik von URL-Parsern bleiben Gegenstand des Reviews. Aliasse von
`RedirectResponse`, dynamische Attributnamen und statische URL-Literale
liegen außerhalb der Prüfung. Die Hinweise gelten gleichermaßen für
Bestand und neue Stellen und lassen den Guard weiterlaufen.

### Compose runtime

To run only the Compose check, use `make guard GUARD_ARGS='--full --only compose-runtime --base <ref>'`.
The check also includes staged, unstaged and unignored new files. It uses the
standard root Compose file and its local override, with the default services.
Makefile and `*.mk` changes trigger the same Compose run without executing Make recipes.
`GUARD_COMPOSE_RUNTIME_TIMEOUT` sets the shared build, startup and probe budget in
seconds (1–3500, default 180). Cleanup has its own time budget.

Each run builds under a fresh Compose project name and waits for running or
healthy services. Its bridges are internal and isolated from the host, host
ports are omitted, and project bind mounts use temporary copies. External
networks, shared volumes, remote build contexts and unsupported configuration
options report `MISSING`. Build steps run without network access. Docker can
fetch images already specified by the project. Missing Docker access or
recognized network restrictions also report `MISSING`.

The check reads `crontab`, `*.cron`, files under `cron.d/` and extensionless
Cron-named files under `docker/`. Files under `cron.d/` and `*.cron` use the
system crontab format with a user field. A directory named after a service
selects that service, otherwise the check uses `php` or the sole service.
It resolves direct commands and common `flock` wrappers with the job's PATH
(default `/usr/bin:/bin`) and reports missing executables by file and line.
The jobs themselves are never run. Unsupported shell constructs report
`MISSING`.

The **Tests** check (`test`, runs `make test` or `make phpunit`) defaults to
600 seconds. To raise the limit for a project, create `.ai/guard-test-timeout`
in the checked project's root and put the positive integer in seconds on a single line:

```text
1200
```

An invalid value triggers a warning and falls back to 600 seconds. An explicit
`--timeout N` takes precedence for that run. Other checks keep their own limits.

Every finding and hint line of the check scripts starts with a stable rule ID such as `[house-rules/R3]`, `[app-static/S6]` or `[verbraucherschutz/312k]`; the semantic review uses `review/A<axis>`, with a suffix for distinct duties such as `review/A13/312k`. IDs never change when rules are added, so findings stay comparable across runs and `regel:` exceptions in `.ai/guard-profile.yml` can point at a single rule. Axis 13 and `verbraucherschutz` use only `docs/code-guard-ausnahmen.md` for exceptions.

Semantic review axis 13 checks consumer checkout duties under [§ 312k BGB](https://www.gesetze-im-internet.de/bgb/__312k.html), [§ 356a BGB](https://www.gesetze-im-internet.de/bgb/__356a.html), and [§ 312j(3) BGB](https://www.gesetze-im-internet.de/bgb/__312j.html), plus consistency between terms and code. It reviews the current project even when the diff does not touch checkout. Proven violations are blockers; uncertain B2B/B2C scope is a warning. See [the rule and exception format](docs/verbraucherschutz-review.md).

The deterministic `verbraucherschutz` check only searches source text and never decides legal compliance. Its findings in `docs/.guard/results.json` have status `WARN`; see the check log for the missing labels and [axis 13 checklist](claude/skills/code-quality/references/semantic-review.md).

### Assumptions

This grew out of one agency's project template, so it expects:

- a `Makefile` with targets such as `phpstan`, `phpcs`, `test`
- PHP running in a Docker Compose service called `php`
- optionally a local URL in `DOMAIN_NAME` (`.env.local`/`.env`) or
  `GUARD_WEB_URL` for the web-hardening, legal and web-content checks

Projects that differ still work — missing checks show up as `MISSING`.

Some texts (skill, agent, report) are in German. The report language follows
the skill; the checks themselves are language-neutral.

### Installation

```bash
git clone https://github.com/dasdomaindepot/ddd-code-guard.git
cd ddd-code-guard
./install.sh --dry-run   # show what would happen
./install.sh
```

`install.sh` symlinks instead of copying, so `git pull` is all you need to
update. Existing files are never deleted but moved to
`~/.claude-config-backups/<timestamp>/`.

| In the repo | Linked to |
|---|---|
| `claude/skills/code-quality/` | `~/.claude/skills/code-quality` |
| `claude/agents/code-quality.md` | `~/.claude/agents/code-quality.md` |
| `claude/commands/guard.md` | `~/.claude/commands/guard.md` |
| `opencode/agent/code-quality.md` | `~/.config/opencode/agent/code-quality.md` |

### Usage

```bash
# deterministic gates only
~/.claude/skills/code-quality/bin/code-guard
~/.claude/skills/code-quality/bin/code-guard --list          # inventory
~/.claude/skills/code-quality/bin/code-guard --full --boot   # everything, start Docker if needed
~/.claude/skills/code-quality/bin/code-guard --install-make  # add `make guard` to the Makefile
```

In Claude Code, `/guard` runs the full review through the `code-quality`
subagent and writes `docs/quality-report.md`.

Use `code-guard --baseline origin/develop` to compare findings with a local Git
ref. `--base REF` still selects the diff used for changed-file checks and can
be supplied alongside `--baseline`. See [the comparison report](#befunde-mit-einem-git-stand-vergleichen)
for the fields and exit behavior.

`code-guard --lane-test-plan FILE` writes a separate result and per-check logs
under `docs/.guard/lane/` in the Git worktree. The JSON plan uses `schema: 1`,
`scope: "lane-staged"`, a `mode`, a string `reason`, a `files` object mapping
Git-relative test paths to lists of rule names, and `test_argv`.

- `voll` uses normal test detection and accepts `test_argv: null`.
- `auswahl` runs `test_argv` directly from the Git root when the `test` check is
  available and enabled. The frontend test check still uses normal detection.
- `doku` runs `test_argv` as static preparation under the same test timeout
  when the `test` check is available and enabled. Successful preparation and
  the frontend test check are reported as skipped.

The plan path is relative to the invocation directory. The worktree-wide run
marker still applies. The option cannot be combined with `--only`, `--baseline`,
`--full`, `--list`, or `--install-make`.

| Exit code | Meaning |
|---|---|
| `0` | Policy met (`PASS` or `PASS_WITH_GAPS`) |
| `1` | Policy violated or no check could run (`FAIL` or `INCOMPLETE`) |
| `2` | Invocation, setup, measurement, or result-writing error |
| `3` | Unexpected worktree side effect (`UNSAFE`) |
| `4` | Stack startup failed (`--boot`) |
| `5` | An already modified tracked file changed during the checks (`WORKTREE_CHANGED_DURING_RUN`) |

The guard takes snapshots before and after the checks. A difference in the Git
porcelain status takes precedence and yields `UNSAFE`. If that status is
unchanged, the guard compares content fingerprints for the tracked paths that
Git lists as changed. It hashes regular files and symlink targets. A difference
yields `WORKTREE_CHANGED_DURING_RUN` in `results.json` and in `--quiet` output.
The guard leaves the files in place. The snapshots establish a difference
between the two observations. They cannot identify who made the change or see
edits that were reverted between observations.

`docs/.guard/` hides itself from Git.

For expected regeneration, such as Symfony writing `config/reference.php`, set
`generierte_dateien` in the [project profile](claude/skills/code-quality/references/project-profile.md#erwartete-regeneration-generierte_dateien).
The option applies to the side-effect snapshots. Git still shows the generated diff.

#### Statischer Sicherheits-Audit

Die Stufen orientieren sich methodisch an
[google/mantis](https://github.com/google/mantis) (Apache-2.0). Code Guard
verwendet dafür einen eigenen, rein statischen Ablauf.
Methodik und Fachreferenzen aus
[cloudflare/security-audit-skill](https://github.com/cloudflare/security-audit-skill) (MIT),
unverändert unter `references/cf-security/`. Passende Fachreferenzen werden je
Projekt ausgewählt; im normalen Lauf höchstens drei, mit `--deep` auch weitere.
Das lokale Modell über `opencode` darf nur im Projektordner lesen. Es bekommt die
Referenzen seiner Stufe und die Ausgabeprüfung des Scripts deshalb als Text im
Auftrag, zusammen höchstens 96 KiB. Claude und Codex erhalten die Pfade. Fehlt eine
Referenz oder wird der Auftrag zu groß, bricht der Lauf vor dem ersten
Agentenaufruf mit Exit 2 ab.

Das lokale Modell hat keine Git- und Shell-Werkzeuge. Für die Historienstufe fügt
das Script deshalb die Git-Historie ohne Autoren als Text ein, höchstens 56 KiB:
neueste Commits mit Beschreibung und Dateinamen, ältere nur mit Betreff. Der Text
nennt, wie viele Commits enthalten sind. Lässt sich die Historie nicht lesen, bricht
der Lauf vor dem ersten Agentenaufruf mit Exit 2 ab.

Endet ein Agentenaufruf mit einem Fehler, wiederholt das Script die Stufe genau
einmal von vorn, auch wenn schon eine Ausgabedatei vorliegt. Eine fehlende oder leere
Ausgabedatei zählt trotz Exit 0 als Fehler. Nach einem Zeitlimit
gibt es keine Wiederholung. Scheitert auch der zweite Versuch, endet der Lauf mit
Exit 2. Die Konsole nennt nur Stufe, Exit und den Pfad der Fehlerdatei. Die
Agentenausgabe selbst liegt, auf 256 KiB begrenzt und nur für den eigenen Benutzer
lesbar, unter `docs/.guard/security-audit/fehler-<stufe>-<versuch>.log`. Alle Aufrufe
mit Exit stehen im Report und in `docs/.guard/security-audit/agentenaufrufe.md`; nach
einem Abbruch bleibt der bisherige Report stehen, dann gilt nur diese zweite Datei.

`code-guard --security-audit --project DIR` prüft das gesamte Projekt in sechs
getrennten Agentenstufen: Historie, Bedrohungsmodell, Plan, Suche, Dubletten und
Gegenprüfung. Vorgabe ist Qwen4 über `opencode`; mit `--agent claude` oder
`--agent codex` lässt sich der Agent ausdrücklich wechseln. Der Lauf weist den
Agenten an, keinen Projektcode, keine Tests, Builds oder Netzwerkbefehle
auszuführen, und endet nach der Gegenprüfung. Er reproduziert keine
Schwachstellen und führt keine Exploits aus. Technisch erzwungen wird nur, dass
außer den Ausgabedateien keine Projektdatei geändert wird (sonst Exit 3); den
Lauf deshalb nur in einer Umgebung starten, in der der Agent nichts Schädliches
ausführen kann. Jede Stufe
muss eine Ausgabedatei unter `docs/.guard/security-audit/` liefern, sonst bricht
der Lauf ab. Der öffentliche Report unter `docs/quality-report.md` enthält zu Funden
nur ID, Schwere, Datei:Zeile und Status, bei geschlossenen und erneut gemeldeten Funden auch
den früheren Stand dieser Angaben. Details stehen lokal in
`docs/security/findings.jsonl`; diese Datei muss im Projekt ignoriert sein.
Jede Stufe beantwortet zusätzlich, ob sich Auftrag, Referenzen und Script
widersprechen. Widersprüche innerhalb des geprüften Projekts gehören nicht dazu. Der
Report nennt je Stufe „keine“, „gemeldet“, „keine Antwort“ oder
„nicht beantwortet“, wenn der Agent etwas dafür Nötiges nicht lesen konnte.

Füllen mehrere Stellen dieselbe gefährliche Senke, etwa eine ungeschützte Ausgabe von
Meldungen im Layout, meldet die Suche jede Schreibstelle mit veränderlichem Wert als
eigenen Kandidaten. Die Gegenprüfung verwirft die Senke erst, wenn sie jeden Weg
dorthin widerlegt hat. Dabei beurteilt ein Paket auch Schreibstellen, die Kandidaten
eines anderen Pakets sind. Das Script führt solche Zusatzeinträge mit dem Fund an
derselben Datei und Zeile mit derselben Fehlerklasse zusammen; gängige Synonyme wie
„Cross-Site Scripting“ und „xss“ zählen als gleich. Das gilt auch, wenn die Pakete die
Stelle verschieden benennen (`symbol`), solange jedes dort nur einen Namen nennt und nur ein
Fund in Frage kommt. Benennt ein Paket die Klasse anders,
entsteht trotzdem nur ein Fund, wenn es als `stelle` die `kandidat_id` nennt, die das
Script dieser Schreibstelle gegeben hat. Andere Dateien und Zeilen bleiben immer eigene
Funde, auch wenn ein Urteil eine ganze Gruppe umfasst. Eine andere Fehlerklasse an
derselben Zeile bleibt ein eigener Fund, wenn die `stelle` fehlt oder ein Paket dort
selbst mehrere Klassen unterscheidet. Nennt ein Paket an einer Zeile mehrere Funde
derselben Klasse mit verschiedenen Namen, bleiben auch sie getrennt. Mit Urteilen anderer
Pakete führt das Script sie nur bei gleichem Namen zusammen oder wenn die `stelle` genau
einen davon zuordnet. Ein dritter Name aus einem anderen Paket wird sonst ein eigener Fund,
unabhängig von der Reihenfolge der Pakete. Im Zweifel stehen also mehrere Funde da. Auch zwei
Kandidaten der Suche an derselben Zeile bleiben getrennt, wenn die Urteile
verschiedene Namen tragen.

Beim Zusammenführen gilt das strengste Urteil in der Reihenfolge offen, bedingt,
erledigt, verworfen, bei offenen Funden die höchste Schwere. Klasse, Name und
Fingerabdruck stammen aus dem ersten Urteil mit dem geltenden Status, bei abgeschlossenen
aus dem ersten überhaupt. Das Paket, dem der Kandidat gehört, geht dabei vor. Der Report
nennt die Zahl der zusammengeführten Stellen und bei widersprüchlichen Urteilen Datei:Zeile
und den Status je Paket.

Vor der Dublettenstufe nummeriert das Script die Kandidaten der Suche mit
`kandidat_id`. Der Agent nennt nur Gruppen dieser IDs, den Originaltext setzt das
Script ein. Jeder Kandidat ist danach genau einmal vertreten, einzeln oder unter
`einzelkandidaten` einer Gruppe. Mehrfach zugeordnete Kandidaten bleiben einzeln,
Einträge ohne bekannte ID entfallen. Ausgabe und Report nennen die Anzahlen.

Die Gegenprüfung läuft in Paketen von höchstens 15 Kandidaten
(`gegenpruefung-paket-<n>`), Wiederholung und Korrektur gelten je Paket. Jedes Urteil
nennt die IDs der bewerteten Kandidaten. Eindeutige Formabweichungen bereinigt das
Script selbst. Bei weiteren Formfehlern behält es die gültigen Urteile und lässt den
Agenten die fehlerhaften einmal korrigieren; die Fassung davor bleibt als
`06-gegenpruefung-paket-<n>-vor-korrektur.json` liegen. Der Report nennt je Paket,
wie viele Einträge nicht auswertbar blieben und welche Kandidaten kein gültiges
Urteil haben. In beiden Fällen ist das Verdikt mindestens YELLOW. Ohne Kandidaten der Suche
entfällt der Aufruf für Dubletten, ohne jeden Kandidaten auch der für die Gegenprüfung.

Die `datei` eines neuen Urteils muss im Projekt existieren, auch bei erledigt und verworfen. Sonst zählt
es als Formfehler, und sein Text gelangt weder in den Report noch in ein Todo. Die cf-Engine übergeht
solche Verwerfungen und nennt ihre Anzahl in der Ausgabe. Gespeicherte Funde zu inzwischen gelöschten
Dateien bleiben gültig.

Einzige Ausnahme: Wurde die Datei eines gespeicherten Funds gelöscht, schließt ihn ein Urteil `erledigt`.
Dafür muss der Eintrag den Fingerabdruck des Urteils kennen, als eigenen oder als Alias, und genau denselben
Pfad tragen. Ein Fund zu einer anderen Datei wird so nie geschlossen. Ein Urteil `verworfen` bleibt auch dann
ein Formfehler. Kann das Script nicht feststellen, ob die Datei fehlt, oder liegt unter dem Pfad jetzt ein
Ordner, gilt die Ausnahme nicht. Die cf-Engine kennt kein `erledigt`. Dort und bei älteren Einträgen, deren
Fingerabdruck das Script nicht berechnet hat, setzt man den Status in `findings.jsonl` von Hand.

Damit es zu solchen Funden ein Urteil geben kann, legt das Script gespeicherte offene und bedingte Funde,
deren Datei fehlt, selbst der Gegenprüfung vor, auch wenn die Suche sie nicht nennt. Sie tragen das Feld
`datei_fehlt` und eine eigene `kandidat_id`, laufen nicht durch die Dublettenstufe und füllen das letzte
Paket auf; die Paketgröße bleibt. Der Report nennt ihre IDs unter „Vollständigkeit der Gegenprüfung“. Der
Code kann verschoben sein, deshalb schließt das Script sie nie ohne Urteil:

- `erledigt` schließt den Fund nach den Regeln oben.
- Findet die Gegenprüfung den Fehler in einer anderen Datei, entsteht dort ein neuer Fund. Der alte bleibt
  offen, bis ein Lauf ihn als erledigt beurteilt oder man seinen Status von Hand setzt.
- Ohne Urteil bleibt der Fund offen oder bedingt, und das Verdikt ist mindestens YELLOW.

Bei jedem offenen und bedingten Fund ohne Datei steht im Report hinter Datei:Zeile „(Datei fehlt)“. Die
cf-Engine hat keine Gegenprüfung in Paketen, dort gibt es nur diesen Hinweis.

Den Fingerabdruck eines Funds berechnet das Script aus Datei, Fehlerklasse und dem
Namen der Funktion, Route oder Einstellung mit der Ursache, ohne Zeilennummer.
Über Läufe hinweg gehört ein Fund nur dann zu einem gespeicherten Eintrag, wenn dieser den
Fingerabdruck schon kennt, als eigenen oder als Alias. Zeile, Zeilentext und Fehlerklasse
allein ordnen nie zu.

- **Aliasse:** Führt ein Lauf Urteile mit verschiedenen Namen zu einem Eintrag zusammen,
  speichert das Script die Fingerabdrücke der übrigen Namen in dessen Feld `aliasse`. Später
  zählt jeder dieser Namen wie der des Eintrags, eine Verwerfung bleibt also bestehen und
  gilt für alle. Bleibt der Eintrag offen oder bedingt, werden nur Namen gespeichert, deren
  Urteile denselben Status haben: Ein verworfenes oder erledigtes Urteil wird dort nie zum
  Alias, denn seine Wiederholung würde den Eintrag sonst schließen. Ein abgeschlossener Eintrag
  lernt die Namen abgeschlossener Urteile. Keinen Alias lernt das Script außerdem, wenn
  - der Name schon zu einem Eintrag gehört oder der Lauf ihn in mehreren Funden nennt,
  - der Lauf zum Namen des Eintrags mehrere Funde nennt,
  - zum Namen des Eintrags mehrere Einträge gespeichert sind oder gerade ein weiterer entsteht.
- **Unbekannter Name:** Ein offener oder bedingter Fund unter einem Namen, den der Eintrag
  nicht kennt, bekommt immer einen eigenen Eintrag, auch bei gleicher oder geringerer Schwere
  und auch, wenn der Lauf ihn mit dem bekannten Namen zusammengeführt hat. Hat der Lauf ein
  erledigtes oder verworfenes Urteil unter unbekanntem Namen mit genau einem bekannten Eintrag
  zusammengeführt, bekommt es keinen eigenen Eintrag. Meldet ein späterer Lauf nur diesen Namen und
  ist er kein Alias geworden, entsteht ein eigener Eintrag, und der offene bleibt stehen.
- **Höhere Schwere:** Ein offener Eintrag behält bei gleicher oder geringerer Schwere seine
  Schwere und Beschreibung. Meldet ein Lauf denselben Namen mit höherer Schwere, entsteht
  ein weiterer Eintrag mit eigener Schwere und Beschreibung.
- **Abgeschlossene Einträge:** Trifft ein neuer Fund einen erledigten oder verworfenen Eintrag,
  behält dieser seinen Status, und der Report nennt ihn unter „Erneut gemeldete
  abgeschlossene Funde“.

Mehrere Funde mit demselben Namen in einer Datei bleiben getrennt. Das Script ordnet sie
zuerst nach gleicher Zeile und dann nach Zeilenfolge zu. Weil sich Zeilen verschoben haben
können, schließt oder verdeckt es dabei nur, was eindeutig ist:

- Ein Urteil schließt einen offenen Eintrag auf derselben Zeile oder stuft ihn auf bedingt
  zurück, wenn der Lauf alle gespeicherten Zeilen dieses Namens nennt und keine doppelt vorkommt. Ist kein Fund des
  Namens mehr offen und sind es mindestens so viele wie Einträge, schließt es auch auf
  anderen Zeilen.
- Ein abgeschlossener Eintrag gilt für einen erneut offenen Fund, wenn alle Einträge des
  Namens abgeschlossen sind und der Lauf nicht mehr Funde als Einträge nennt. Sonst gilt er
  nur auf derselben Zeile, und nur wenn der Lauf genau die gespeicherten Zeilen nennt und dort
  alles offen meldet, was nicht abgeschlossen gespeichert ist.

Im Zweifel entsteht ein weiterer Eintrag, und der offene bleibt stehen. Findet auch später
kein Lauf eine eindeutige Zuordnung, setzt man den Status in `findings.jsonl` von Hand auf
`verworfen` oder `erledigt`.

Eine Grenze bleibt: Kennt das Script zu einem Namen nur einen Eintrag und meldet ein Lauf statt
seiner einen einzigen anderen Fund mit demselben Namen oder einem Alias, hält das Script ihn für
den alten auf verschobener Zeile:

- Ein offener Eintrag behält Status und Text, wenn der andere Fund offen ist und höchstens
  gleiche Schwere hat. Höhere Schwere bekommt einen eigenen Eintrag. Ein bedingter Eintrag
  bleibt ebenso stehen, wenn der andere Fund bedingt ist.
- Wechselt der Status, werden Status und Text des Eintrags überschrieben: Ist der andere Fund
  verworfen, erledigt oder bedingt, wird ein offener Eintrag dadurch geschlossen oder
  herabgestuft. Ein bedingter Eintrag wird ebenso geschlossen oder offen.
- Ein abgeschlossener Eintrag behält Status und Text immer, auch wenn der andere Fund offen ist
  und eine höhere Schwere hat. Der Report nennt ihn dann unter „Erneut gemeldete abgeschlossene
  Funde“, und das Verdikt ist nach der folgenden Regel mindestens YELLOW.

Ein abgeschlossener Eintrag gilt ohne Warnung nur, wenn der erneut offen gemeldete Fund auf derselben
Zeile steht und höchstens die Schwere beim Abschluss hat. Sonst ist das Verdikt mindestens YELLOW, und
der Report nennt am Eintrag den Grund: andere Zeile, höhere Schwere oder beides. Der Status des Eintrags
bleibt unverändert.

- Auch eine reine Zeilenverschiebung desselben Funds löst die Warnung aus. Das ist gewollt, denn das
  Script kann sie nicht von einem anderen Fund gleichen Namens unterscheiden.
- Schließt ein Lauf einen offenen Eintrag, speichert das Script dessen Schwere als
  `schwere_bei_abschluss`. Ein gültiger Wert in `severity` geht vor, etwa bei einem von Hand
  geschlossenen Eintrag.
- Ist Zeile oder Schwere beim Abschluss unbekannt, warnt das Script ebenfalls. Das betrifft vor allem
  Funde, die gleich beim ersten Mal ohne Schwere verworfen wurden, vorher bedingte Funde und ältere
  Einträge.
- Die Warnung gilt für jeden Lauf, der den Fund so meldet. Nach einer Prüfung von Hand beendet man sie,
  indem man in `findings.jsonl` `zeile` und `severity` des Eintrags auf den geprüften Stand setzt. Ist es
  ein anderer Fund, setzt man den Status auf `offen` und trägt `severity` ein.
- Ein erneut als bedingt gemeldeter Fund steht nur im Report und ändert das Verdikt nicht.

Der Report nennt unter „In diesem Lauf geschlossene Funde“ jeden Eintrag, der in diesem Lauf von
offen oder bedingt auf verworfen oder erledigt gewechselt ist, auch bei einer Schließung über einen
Alias: ID, früherer Status und frühere Schwere, frühere und neue Datei:Zeile und neuer Status. Bedingte
Einträge haben keine Schwere, dort steht „ohne Schwere“. Unterscheiden sich die Zeilen, kann die
Stelle verschoben sein oder das Urteil einem anderen Fund gleichen Namens gelten; solche Einträge
von Hand prüfen. Ohne solche Wechsel steht dort „keine“. Schon früher geschlossene
Einträge und eine Herabstufung auf bedingt erscheinen dort nicht. Das Verdikt ändert der Abschnitt nicht.

Einträge ohne `aliasse` aus früheren Läufen gelten unverändert weiter. Ältere Einträge mit einem vom
Agenten gelieferten Fingerabdruck bleiben samt Status erhalten; derselbe Fund kann
daneben einmal neu erscheinen.

Zielordner, Schreibrechte und die vorhandene `findings.jsonl` prüft das Script vor dem
ersten Agentenaufruf und bricht bei einem Fehler mit Exit 2 ab. Report und
`findings.jsonl` ersetzt es erst, wenn beide vollständig vorliegen. Stufendateien und
`findings.jsonl` sind nur für den eigenen Benutzer lesbar.

Bei einer noch offenen Voraussetzung außerhalb des Codes erhält der Fund den
Status `bedingt` ohne Severity. Der Report zeigt solche Funde unter „Offene
Voraussetzungen“ und bleibt mindestens YELLOW.

Für Tests ersetzt `GUARD_SECURITY_AGENT_STUB` den Modellaufruf durch ein
ausführbares Testprogramm. Es erhält Agent, Stufe, Projektpfad, Ausgabepfad und
Prompt als fünf Argumente. Die Zeitgrenzen je Agentenaufruf steuern die
Umgebungsvariablen `GUARD_SECURITY_CALL_TIMEOUT` (alle Stufen außer dem
cf-Engine; Vorgabe 7200 Sekunden für das lokale Modell über `opencode`,
1800 Sekunden für Claude und Codex) und `GUARD_SECURITY_CF_TIMEOUT` (Vorgabe
14400 Sekunden für den cf-Engine); ein Wert von 0 lässt den Lauf unbegrenzt
laufen. Für `opencode` entfernt das Script `OPENCODE_DISABLE_AUTOCOMPACT` aus der
Umgebung, weil lange Stufen ohne Kontextverdichtung das Kontextfenster
überschreiten. Eine in der opencode-Konfiguration abgeschaltete Verdichtung
ändert es nicht.

`opencode` verdichtet nur rechtzeitig, wenn es die Kontextgrenze des Modells kennt.
Fehlt sie beim verwendeten Modell in `OPENCODE_CONFIG_CONTENT`, ergänzt das Script
200000 Token Kontext und 32000 Token Ausgabe;
`GUARD_SECURITY_OPENCODE_CONTEXT` und `GUARD_SECURITY_OPENCODE_OUTPUT` ändern diese
Vorgaben. Verwendet wird das Modell aus `GUARD_SECURITY_OPENCODE_MODEL`, sonst aus
`model`, sonst das einzige eingetragene. Eine vorhandene Grenze und alle übrigen
Einträge bleiben erhalten. Steht das Modell nicht in `OPENCODE_CONFIG_CONTENT`, gibt
das Script nur einen Hinweis aus: Die Grenze gehört dann in die
opencode-Konfigurationsdatei oder ausdrücklich in `GUARD_SECURITY_OPENCODE_CONTEXT`,
das in diesem Fall Vorrang vor der Datei hat. Ungültiges JSON und ungültige Grenzen
brechen vor dem ersten Agentenaufruf mit Exit 2 ab, ohne den Inhalt auszugeben.

`--profile quick|standard|deep` wählt die Prüftiefe; `quick` ist die Vorgabe
mit sechs Stufen und Qwen4. `standard` und `deep` verwenden Claude oder Codex.
`--deep` ist ein Alias für `--profile deep`. Der Plan schreibt einen
Coverage-Ledger mit mindestens acht Einheiten. Vier Such-Batches prüfen nur ihre
Einheiten samt allen Schreibstellen der Senken darin, ein Kritiker ergänzt
übersehene Oberflächen. `deep` bearbeitet neue Einheiten in genau einer weiteren Suchwelle; `standard` stellt sie zurück.
Der lokale Ledger `docs/security/coverage-ledger.json` speichert Status,
Quellhash und Laufdatum. Unveränderte abgedeckte Einheiten bleiben sichtbar,
geänderte und offene Einheiten erhalten Vorrang. Der öffentliche Report nennt
nur Abdeckungs-IDs und Zähler. Deep kostet für ein mittleres Projekt ungefähr
1,4 Mio. Tokens und 45 Minuten bei bis zu elf Agentenaufrufen. Ein erschöpftes
Codex-Kontingent beendet den Lauf mit Exit 2.

`--engine cf` startet den vollständigen Ablauf der unveränderten
Cloudflare-Referenz in einem Agentenaufruf. Ergebnisse liegen lokal unter
`docs/.guard/security-audit/cf/run-N`; die öffentlichen Funde werden über
denselben Gegenprüfungs- und Reportweg übernommen. Die Engine benötigt Claude
oder Codex. Projektcode, Builds, Tests und Netzwerkzugriffe sind im Audit
untersagt; fehlende Sandbox-Belege bleiben `bedingt`.

Der monatliche Sicherheits-Turnus akzeptiert `--security-profile` und
`--security-engine`. Für einen Deep-Lauf über mehrere Projekte führt
`bin/guard-security-all` eine Liste absoluter Pfade nacheinander aus
(Vorgabe `~/.config/code-guard/projects.txt`). Beispiel-Crontab:

```cron
0 3 1 * * /pfad/zum/repo/claude/skills/code-quality/bin/guard-security-all --security-profile deep --agent claude >> /var/log/guard-security-all.log 2>&1
```

Für das ganze Audit gilt im Turnus ein Gesamtlimit. Mit dem lokalen Modell über
`opencode` sind es 43200 Sekunden (12 Stunden), weil ein vollständiges Audit mit
einer wiederholten Stufe knapp sechs Stunden dauert.
`GUARD_WEEKLY_SECURITY_LOCAL_TIMEOUT` ändert diesen Wert in ganzen Sekunden; 0 hebt
das Limit auf. Mit Claude und Codex bleiben es 1800 Sekunden für `quick`, 5400 für
`standard`, 10800 für `deep` und 14400 für die cf-Engine. `--guard-timeout N` hat
immer Vorrang. Läuft das Limit ab, endet `guard-weekly` mit Exit 13, nennt Limit
und zuletzt abgeschlossene Stufe und beendet die noch laufenden Agentenprozesse
des Audits. Unter Linux findet es über `/proc` auch solche in einer eigenen Sitzung,
sofern sie die Umgebung des Audits geerbt haben. Nicht erfasst werden Prozesse, die
mit geleerter Umgebung in einer eigenen Prozessgruppe laufen. Auf Systemen ohne
`/proc` erreicht das Limit nur die Prozessgruppe des Audits.

Strg+C (INT) und TERM beenden `guard-weekly` während des Audits mit denselben
Grenzen. Nach jedem abgebrochenen Audit stehen die Dateien unter `docs/security`,
die das Audit schreibt, wieder auf dem Stand davor; neu angelegte werden entfernt.
So startet der nächste Lauf normal.

Ist das Audit gelungen, bleiben Fundspeicher und Coverage-Ledger auch nach einem
späteren Abbruch erhalten; `.gitignore` und Report gehen bis zum Commit auf den Stand
davor zurück. Fällt Vikunja beim Anlegen der Todos aus (Exit 16), merkt sich
`guard-weekly` die Funde ohne Todo in `guard-weekly-pending-todos` im Git-Verzeichnis
und holt genau diese im nächsten Lauf nach.

Hat das Audit einen Fund auf verworfen oder erledigt gesetzt, schließt `guard-weekly` sein Todo.
Der Kommentar nennt dabei den früheren Status, die frühere Schwere und Datei:Zeile sowie den neuen
Status und die neue Datei:Zeile, aber keine Fundtexte. Unterscheiden sich die Zeilen, die Schließung
von Hand prüfen. Den früheren Stand speichert das Audit im Eintrag als `vor_abschluss`. Scheitert der
Kommentar, bleibt das Todo offen (Exit 16), und der nächste Lauf holt beides mit derselben Begründung
nach. Ohne gespeicherten früheren Stand nennt der Kommentar nur den Status. Das betrifft Funde, die nie
offen oder bedingt waren, von Hand geschlossene und ältere Einträge.

Meldet der Lauf einen abgeschlossenen Fund erneut als offen und warnt der Report deshalb (andere Zeile,
höhere Schwere oder unbekannte Angaben beim Abschluss), bleibt ein noch offenes Todo offen. Ein Kommentar
nennt den Grund. Warnt ein späterer Lauf nicht mehr, wird das Todo wie üblich geschlossen.

Ändert das Audit Projektdateien (Exit 3), schreibt es keinen neuen Report. Im Todo-Modus wird der
Seiteneffekt ein Todo, auch beim ersten Audit eines Projekts, danach endet `guard-weekly` mit Exit 15. Es
committet nichts, ein älterer Report behält sein Datum, und der Lauf zählt nicht als Prüfung des
Kalendermonats. Weil er keinen Fund beurteilt hat, legt er zu gespeicherten Funden keine Todos an und
kommentiert oder schließt keine. Ausstehende Todos holt der nächste Lauf mit neuem Report nach; auch
Warnungen und Schließungen richten sich erst wieder nach dessen Report. Scheitert das Anlegen des Todos zum Seiteneffekt, endet der Lauf mit Exit 16.

Das Todo zum Seiteneffekt entsteht im Todo-Modus nach jedem Exit 3, im Sicherheits- wie im Gate-Turnus. Das
gilt auch, wenn nur geduldete Dateien wie `.env` abweichen (siehe `--ignore-dirty`). Das Todo nennt dann ihre
Namen, und der Lauf setzt sie nicht zurück. Betroffene Pfade außerhalb des Projekts bleiben unverändert
und erscheinen im Log und im Todo. Ein schon offenes Todo bekommt einen Kommentar und bleibt offen,
bis ein Lauf ohne Exit 3 endet.

Scheitert das Zurücksetzen einer Datei an einem Git-Fehler, setzt der Lauf die übrigen trotzdem zurück und
legt das Todo an. Log und Todo nennen die nicht zurückgesetzten Dateien. Der Lauf endet dann mit Exit 15,
ohne Ergebnisdatei des Guards mit Exit 13. Bis jemand die Dateien bereinigt, sperren sie den nächsten Lauf.

Vorgemerkte Änderungen sperren den Turnus auch bei einem passenden `--ignore-dirty`-Muster (Exit 10).
So gelangen sie nicht in den Report-Commit. Liegt das Projekt in einem Unterordner des Repos, gelten die
geduldeten Muster, auch die Vorgaben wie `.env` und `*.bak`, nur innerhalb des Projekts. Änderungen
außerhalb sperren immer (Exit 10), etwa an einer `.env` in der Repo-Wurzel.

Geduldete versionierte Dateien legt der Lauf für den Branchwechsel beiseite und schreibt sie am Ende zurück.
Scheitert der Rückwechsel auf den Ausgangsbranch (Exit 13), schreibt er sie auf dem Zielbranch zurück, sofern
dort keine anderen Änderungen liegen. Sonst nennt die Meldung den Ort der Sicherung, die dann liegen bleibt.

Das Verdikt in Log und Commit-Betreff übernimmt `guard-weekly` aus dem Report des Laufs. Fehlt es dort,
ist es nicht lesbar oder hat der Lauf keinen neuen Report geschrieben, steht dort `UNBEKANNT`, nie GREEN,
und das Log nennt den Grund.

`--dry-run` zeigt die geplanten Aufrufe. Ein Projektfehler stoppt die weiteren
Projekte nicht; die Zusammenfassung enthält jeden Exit-Code.

#### Weekly run

`bin/guard-weekly --project DIR` is meant for cron: it checks the worktree is
clean, prepares the development branch, runs `code-guard --boot`, lets an
agent (`opencode`, `claude` or `none`) write the report text and commits only
`docs/quality-report.md`. While a report is `open`, later runs leave it alone;
`guard-weekly --acknowledge` marks it done. `--full` makes it a complete run
(coverage, mutation testing, e2e, asset build, browser audit) with up to 4 hours
per expensive check (`--expensive-timeout N`, `0` = unlimited) and no overall
limit (`--guard-timeout N` to set one).

### Project profile

`.ai/guard-profile.yml` can hold justified exceptions (`ausnahmen:` with
`check`, optional `befund`, `pfad`/`muster`, mandatory `grund`, optional
`ablaufdatum` and `nur_umgebung: dev`) for `form-protection`, `web-content`,
`web-exposure` and `gate-integrity`. Every suppressed finding stays visible as a
hint; an exception without a reason or past its expiry date counts as a finding.
`projekt_art: intern` marks an internal tool behind SSO: SEO and form spam
protection findings are skipped with a hint, accessibility and favicons stay
active. A stack trace on the error page is only a hint while the local instance
runs in Symfony dev mode. Keys and examples:
`claude/skills/code-quality/references/project-profile.md`.
`checks_aus` disables whole checks with a reason; `dateien_aus` excludes
project files from file-based checks and semantic review. `secrets` and
`gate-integrity` always inspect them. New blocking-check disablements are
guarded by gate-integrity rule G9.

For projects without password login, select invitation links in
`.ai/guard-profile.yml`. Omit this block to keep the default password checks.

```yaml
auth-policy:
  modus: einladungslink
  parameter: inviteKey
  datei: src/Controller/InviteController.php
  methode: resolveKey
  # nginx: config/nginx/invite.inc
```

The same blocking check reports key validation (at least eight characters),
rate limiting and session lifetime in `docs/.guard/results.json`.
See [supported patterns and limits](claude/skills/code-quality/references/project-profile.md#einladungslinks).

### Policy

Thresholds live in `claude/skills/code-quality/guard-policy.yml`.

### Commit-message hook

Set `commit_ticketnummer` to `pflicht`, `aus` or `verboten` in the target
repository's `.ai/guard-profile.yml`. These values require, ignore or forbid
ticket references. All three enable the German-language and umlaut checks.
Run the following command from the target worktree, using the path to your
ddd-code-guard checkout:

```bash
/path/to/ddd-code-guard/install.sh --commit-msg
```

The installer adds a symlink in Git's active hooks directory. It preserves
`core.hooksPath`, `pre-commit` and any existing `commit-msg` hook. If
`commit-msg` is already occupied, installation exits with an explanation.
Worktrees sharing that directory also share the hook. To uninstall, remove
the symlink created by the installer. Keep the Guard checkout at the path
used during installation.

The hook uses the same `commit-message` check as the Guard and skips it when
the profile leaves it inactive. It uses Python 3 and PyYAML and expects UTF-8
commit messages. To customize Git's message cleanup, set `commit.cleanup` in
Git configuration. Per-command `git commit --cleanup=…` overrides are invisible
to the hook.

### Contributing

Enable the pre-commit hook once per clone:

```bash
git config core.hooksPath .githooks
```

It runs `gitleaks` (local or via Docker) on staged changes and, if present, a
private denylist of regexes from `~/.config/ddd-code-guard/denylist`
(override with `DDD_GUARD_DENYLIST`) — handy for keeping customer names and
internal hostnames out of a public repo.

Every check has a self-test under `tests/<check>/run.sh` with cases for a
violation, a compliant variant and, where the check knows exceptions, an
exception that must stay silent. Run them from any directory — some bugs only
show up outside the repo. `bash tests/rule-coverage.sh` runs all self-tests and
lists every rule ID that never fired, i.e. a rule without a violation case
(`--strict` makes that an error).

### License

MIT — see [LICENSE](LICENSE).

---

## Deutsch

### Was es ist

KI-Coding-Agenten sind schnell — und behaupten gern „grün", ohne dass es
stimmt. `ddd-code-guard` nimmt dem Modell dieses Urteil ab:

1. **`code-guard`** — ein reines Bash-Script (0 Tokens). Es erkennt, welche
   Prüfungen ein Projekt hat, fährt sie alle in fester Reihenfolge und schreibt
   ein maschinenlesbares Ergebnis nach `docs/.guard/results.json`, dazu ein Log
   je Check. Der Exit-Code ist das Verdikt.
2. **Der `code-quality`-Skill und -Agent** — ein rein lesender Auditor. Er fährt
   das Script und prüft danach den Diff auf den Achsen, die kein Werkzeug
   abdeckt: Anforderungsdeckung, erfundene Services oder ENV-Variablen,
   Autorisierung auf Objektebene, Migrationsrisiken. Ergebnis ist
   `docs/quality-report.md` — so geschrieben, dass ein Coding-Agent ihn
   abarbeiten kann.

Der Auditor **ändert nie Projektcode**. Seine einzige Schreibdatei ist der
Report.

### Prüfungen

`code-guard` erkennt, was vorhanden ist, und meldet alles andere als `MISSING`,
statt zu improvisieren. Die Tabelle oben im englischen Teil gilt unverändert:
Composer, PHPStan, phpcs, Deptrac, Linter, Tests, Coverage, Infection, E2E,
npm-Skripte, die Web-Härtung und die Rechtstexte (Impressum, Datenschutz, AGB)
der lokal laufenden Instanz. Teure Checks
laufen nur mit `--full`.

Der Check **Tests** (`test`, über `make test` oder `make phpunit`) hat ein
Standardlimit von 600 Sekunden. Für ein höheres Limit legst du im geprüften
Projekt `.ai/guard-test-timeout` an. Die Datei enthält eine Zeile mit einer
positiven ganzen Zahl in Sekunden, zum Beispiel `1200`. Bei einem ungültigen
Wert meldet der Guard eine Warnung und verwendet 600 Sekunden. Ein ausdrücklich
übergebenes `--timeout N` hat für diesen Lauf Vorrang.

Jede Befund- und Hinweiszeile der Check-Scripts beginnt mit einer stabilen Regel-ID wie `[house-rules/R3]`, `[app-static/S6]` oder `[verbraucherschutz/312k]`; das semantische Review nutzt `review/A<Achse>` und bei einzelnen Pflichten eine Unterkennung wie `review/A13/312k`. Die IDs ändern sich nicht, wenn Regeln dazukommen – Befunde bleiben über Läufe vergleichbar, und `regel:`-Ausnahmen in `.ai/guard-profile.yml` können auf eine einzelne Regel zeigen. Für Achse 13 und `verbraucherschutz` gilt ausschließlich `docs/code-guard-ausnahmen.md`.

Achse 13 prüft bei Verbraucher-Checkouts [§ 312k BGB](https://www.gesetze-im-internet.de/bgb/__312k.html), [§ 356a BGB](https://www.gesetze-im-internet.de/bgb/__356a.html), [§ 312j Abs. 3 BGB](https://www.gesetze-im-internet.de/bgb/__312j.html) und die Übereinstimmung von AGB und Code. Sie prüft den aktuellen Projektstand auch ohne Checkout-Diff. Belegte Verstöße sind Blocker; unklare B2B/B2C-Einordnung ist eine Warnung. [Regel und Ausnahmeformat](docs/verbraucherschutz-review.md).

Der deterministische Check `verbraucherschutz` sucht nur Text in Abhängigkeiten, Routen und Templates. Fehlende Beschriftungen erscheinen in `docs/.guard/results.json` als `WARN`; die Einzelheiten stehen im Check-Log. Eine rechtliche Bewertung erfolgt erst in Achse 13.

### Annahmen

Entstanden aus dem Projekt-Template einer Agentur, deshalb erwartet es:

- ein `Makefile` mit Targets wie `phpstan`, `phpcs`, `test`
- PHP in einem Docker-Compose-Service namens `php`
- optional eine lokale URL in `DOMAIN_NAME` (`.env.local`/`.env`) oder
  `GUARD_WEB_URL` für die Web-Härtung

Andere Projekte funktionieren auch — fehlende Prüfungen erscheinen als `MISSING`.

### Installation

```bash
git clone https://github.com/dasdomaindepot/ddd-code-guard.git
cd ddd-code-guard
./install.sh --dry-run   # zeigt, was passieren würde
./install.sh
```

`install.sh` verlinkt symbolisch statt zu kopieren — ein `git pull` genügt zum
Aktualisieren. Vorhandene Dateien werden nie gelöscht, sondern nach
`~/.claude-config-backups/<zeitstempel>/` verschoben.

### Benutzung

```bash
~/.claude/skills/code-quality/bin/code-guard                 # alle Gates
~/.claude/skills/code-quality/bin/code-guard --list          # Inventar
~/.claude/skills/code-quality/bin/code-guard --full --boot   # alles, Docker bei Bedarf starten
~/.claude/skills/code-quality/bin/code-guard --install-make  # `make guard` ins Makefile
```

In Claude Code startet `/guard` das volle Review über den
`code-quality`-Subagenten und schreibt `docs/quality-report.md`.

Exit-Codes: `0` Policy erfüllt · `1` Policy verletzt oder kein Check ausführbar ·
`2` Fehler bei Aufruf, Einrichtung, Messung oder Ergebnisausgabe ·
`3` unerwartete Nebenwirkung im Worktree (anhalten und nachsehen) ·
`4` Umgebung ließ sich nicht starten (`--boot`) ·
`5` eine bereits geänderte versionierte Datei änderte sich während der Checks
(`WORKTREE_CHANGED_DURING_RUN`).

#### Befunde mit einem Git-Stand vergleichen

```bash
code-guard --baseline origin/develop
code-guard --baseline origin/develop --base origin/main
```

`--baseline REF` misst den angegebenen lokalen Git-Commit in einem temporären
Checkout. Der normale Lauf prüft den aktuellen Arbeitsstand. `--base REF`
bestimmt weiterhin die Diff-Basis für Prüfungen geänderter Dateien. Beide
Optionen sind kombinierbar.

Die Basismessung verwendet das aktuelle Projektprofil, einschließlich
`ausnahmen`, sowie dieselbe Check-Auswahl und dieselben expliziten Zeitlimits.
Sie verwendet den Host und lässt Web-Checks und den laufenden Docker-Stack
aus. Vorhandene lokale Abhängigkeiten und unversionierte Dateien werden nicht
in den Checkout kopiert. Projekt- und Paket-Skripte können auf dem Host laufen.
Verwende dafür vertrauenswürdige Refs.

`docs/.guard/results.json` enthält zusätzlich `baseline` mit Ref, vollem
Commit-Hash, Zählungen und Befunden. Der Fingerabdruck enthält Check, Regel,
projektbezogene Datei und normalisierte Fundstelle. Zeilennummern dienen
der Anzeige und gehen nicht in den Fingerabdruck ein. `new` steht für neue
Befunde, `worsened` für einen höheren Schweregrad an derselben Fundstelle,
`existing` für „schon in der Basis“ und `resolved` für behobene Befunde.
Mehrfache gleiche Fundstellen werden einzeln gezählt. Der Bericht erfasst
strukturierte Diagnosen aus den Check-Logs. Meldet ein Werkzeug nur einen
Fehler ohne auswertbaren Einzelbefund, bleibt der Check als Vergleichslücke
sichtbar.

Bei fehlender Basis oder fehlender Vergleichsmessung lautet
`baseline.status` `MISSING`. Messbare Checks bleiben im Vergleich sichtbar.
Befunde ohne Gegenmessung stehen als `uncompared` oder `baseline_only` im
Bericht. Das aktuelle Gesamtverdikt steht weiterhin in `verdict`. Ein
vollständiger Vergleich übernimmt den normalen Exit-Code, auch bei
unverändertem Altbestand. `MISSING` ergibt Exit 2. Die Seiteneffekt-Exits
3 und 5 haben Vorrang.

Für erwartete Regeneration wie bei `config/reference.php` gibt es im
Projektprofil die Option `generierte_dateien`. Git zeigt den erzeugten Diff
weiterhin an.

Für den wöchentlichen Turnus per Cron gibt es `bin/guard-weekly` — Details im
englischen Teil und in `guard-weekly --help`. Mit `--full` wird daraus ein
Komplett-Lauf mit allen teuren Checks (bis 4 Stunden je Check, einstellbar).

### Commit-Nachrichten vor dem Commit prüfen

Im Zielrepository `commit_ticketnummer` in `.ai/guard-profile.yml` auf
`pflicht`, `aus` oder `verboten` setzen. Das Feld steuert die Prüfung von
Ticketverweisen. Alle drei Werte aktivieren die Sprach- und Umlautprüfung.
Im Ziel-Worktree mit dem Pfad zum ddd-code-guard-Klon ausführen:

```bash
/pfad/zu/ddd-code-guard/install.sh --commit-msg
```

Der Installer legt einen Symlink im aktiven Hook-Verzeichnis an. Er erhält
`core.hooksPath`, den `pre-commit`-Hook und einen vorhandenen `commit-msg`-Hook.
Ist `commit-msg` bereits belegt, bricht die Installation mit einem Hinweis ab.
Worktrees mit gemeinsamem Hook-Verzeichnis teilen sich den Hook. Zum Rückbau
den angelegten Symlink entfernen. Der Guard-Klon muss am Installationspfad
verfügbar bleiben.

Der Hook verwendet denselben Check `commit-message` wie der Guard und
überspringt ihn bei inaktivem Profil. Er benötigt Python 3 und PyYAML und
erwartet UTF-8-Nachrichten. Abweichende Bereinigungsregeln in Git über
`commit.cleanup` konfigurieren. Einmalige Optionen wie `git commit --cleanup=…`
sind für den Hook unsichtbar.

### Mitentwickeln

Den Pre-Commit-Hook einmal pro Klon aktivieren:
`git config core.hooksPath .githooks`. Er fährt `gitleaks` und, falls vorhanden,
eine private Sperrliste aus `~/.config/ddd-code-guard/denylist` — damit
Kundennamen und interne Hosts nicht in einem öffentlichen Repo landen.

Jeder Check hat einen Selbsttest unter `tests/<check>/run.sh` mit einem Verstoß,
einer konformen Variante und – wo der Check Ausnahmen kennt – einer Ausnahme, die
still bleiben muss. Die Tests aus einem beliebigen Verzeichnis fahren; manche
Fehler zeigen sich nur außerhalb des Repos. `bash tests/rule-coverage.sh` fährt
alle Selbsttests und listet jede Regel-ID, die nie ausgelöst hat – also eine
Regel ohne Verstoß-Fall (`--strict` macht daraus einen Fehler).

Selbsttests warten bis zu 60 Sekunden je nach Startmarke, Port oder
Prozessende. Mit `SELFTEST_WAIT_SECONDS` lässt sich diese Obergrenze ändern,
zum Beispiel mit `SELFTEST_WAIT_SECONDS=120 make test`.

### Lizenz

MIT — siehe [LICENSE](LICENSE).
