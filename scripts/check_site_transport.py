"""One ordinary HTTPS request, without credentials or server changes.

Run from a trusted connection using a current curl. The result describes only
the immediate TLS peer. It does not attest certificate signatures, upstream
links or the behavior of other clients. Never infer origin support behind TLS
inspection. No fallback to disabled certificate checks.
"""
import re
import subprocess
import sys


def describe(log):
    handshake = re.search(r"^\* +SSL connection using ([^\r\n]+)", log, re.M)
    issuer = re.search(r"^\* +issuer: ([^\r\n]+)", log, re.M)
    if not handshake or not issuer:
        return "Unknown. curl did not expose both handshake and issuer.", 2
    peer = issuer[1]
    result = f"Immediate TLS peer only. Issuer {peer}. Negotiated {handshake[1]}."
    if re.search(r"proxy|inspection|intercept", peer, re.I):
        return result + " Intermediary detected. Origin unverified.", 2
    if "TLSv1.3" in handshake[1] and re.search(r"\bX25519MLKEM768\b", handshake[1], re.I):
        return result + " Hybrid key exchange observed for this connection only.", 0
    return result + " X25519MLKEM768 not confirmed. Check client support and hosting.", 2


def main():
    request = subprocess.run(
        ["curl", "-q", "--head", "--verbose", "--silent", "--fail", "--max-time", "20",
         "--proto", "=https", "--tlsv1.3", "--output", "/dev/null", "--write-out", "%{http_code}",
         "https://echoelmusic.com/"],
        capture_output=True, text=True, errors="replace", timeout=25,
    )
    if request.returncode or request.stdout.strip() != "200":
        print(f"Transport not confirmed. curl exit {request.returncode}, HTTP {request.stdout.strip()}.")
        return 2
    # Verbose output may contain environment or proxy credentials. Never print it.
    message, status = describe(request.stderr)
    print(message)
    return status


if __name__ == "__main__":
    sys.exit(main())
