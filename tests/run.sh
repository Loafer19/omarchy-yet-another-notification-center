#!/usr/bin/env bash
# Run all tests. Nothing here touches your real notifications or history:
# the backend tests use a temp HOME/XDG_STATE_HOME/store and stubbed sound
# players.
set -euo pipefail
cd "$(dirname "$0")/.."
tools/sync-ui.sh --check
node tests/model.test.js
bash tests/backend.sh
bash tests/bus.sh
bash tests/bus-e2e.sh
bash tests/redaction.sh
bash tests/revisions.sh
bash tests/prune.sh
bash tests/autohide.sh
bash tests/omapager.sh
bash tests/capture.sh
bash tests/stdin.sh
