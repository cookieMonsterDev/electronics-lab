#!/bin/sh
# Usage: run-bridge.sh FILE.js
# Runs the file's code in EasyEDA Pro through the Run API Gateway bridge and prints the JSON result.
# The bridge (easyeda-api-skill: scripts/bridge-server.mjs) must be listening on 127.0.0.1:49620.
python3 -I -c 'import json,sys; print(json.dumps({"code": open(sys.argv[1]).read()}))' "$1" \
 | curl -s -m 60 -X POST http://127.0.0.1:49620/execute -H 'Content-Type: application/json' --data-binary @-
echo
