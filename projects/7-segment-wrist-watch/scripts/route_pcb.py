"""Autoroute the PCB through the EasyEDA bridge and wait until the job finishes.

Usage: python3 route_pcb.py
The router is slow on this dense board (tens of minutes), so progress is printed as it changes.
"""
import json
import subprocess
import time
from pathlib import Path

HERE = Path(__file__).parent
POLL_INTERVAL_SECONDS = 20
MAX_WAIT_SECONDS = 2 * 60 * 60


def run_js(code):
    reply = subprocess.run([str(HERE / "run-bridge.sh"), "/dev/stdin"], input=code,
                           capture_output=True, text=True, check=True).stdout
    response = json.loads(reply)
    if not response.get("success"):
        raise RuntimeError(response.get("error", reply))
    return response["result"]


def main():
    job_id = run_js((HERE / "easyeda" / "autoroute-start.js").read_text())["jobId"]
    status_code = f'return await eda.pcb_Document.getAutoJobStatus("{job_id}");'
    deadline = time.monotonic() + MAX_WAIT_SECONDS
    last_progress = None
    while time.monotonic() < deadline:
        status = run_js(status_code)
        if status is None:
            # EasyEDA reports no status while another editor tab is active.
            time.sleep(POLL_INTERVAL_SECONDS)
            continue
        if status.get("progress") != last_progress:
            print(time.strftime("%H:%M:%S"), status, flush=True)
            last_progress = status.get("progress")
        if status.get("state") != "running":
            return
        time.sleep(POLL_INTERVAL_SECONDS)
    raise TimeoutError(f"autoroute job {job_id} still running after {MAX_WAIT_SECONDS} s")


if __name__ == "__main__":
    main()
