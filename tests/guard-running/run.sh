#!/usr/bin/env bash
set -euo pipefail
# Die Signaltests laufen auch beim Start aus einer normalen Shell mit SIG_IGN.
exec env --ignore-signal=HUP,INT,TERM python3 "$(dirname "$0")/run.py"
