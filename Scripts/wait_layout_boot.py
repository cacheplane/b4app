"""Bound the last readiness wait on the checkout's or CI runner's own Simulator."""
import subprocess
import sys
import uuid


def wait_ready(device):
    if str(uuid.UUID(device)) != device.lower():
        raise ValueError("Expected one Simulator UUID")
    ready = ["xcrun", "simctl", "bootstatus", device, "-b"]
    try:
        subprocess.run(ready, check=True, timeout=600)
    except subprocess.TimeoutExpired:
        print("Simulator boot stalled. Restarting the selected device once.", file=sys.stderr)
        subprocess.run(["xcrun", "simctl", "shutdown", device], check=True, timeout=60)
        subprocess.run(ready, check=True, timeout=300)


if __name__ == "__main__":
    try:
        wait_ready(sys.argv[1])
    except subprocess.CalledProcessError as error:
        sys.exit(error.returncode if error.returncode > 0 else 1)
    except subprocess.TimeoutExpired as error:
        print(f"Simulator did not become ready: {error}", file=sys.stderr)
        sys.exit(124)
