# Collects the logs players agreed to send and opens a report for each. The game holds no key: it leaves the log in a public message box, this job takes it from there.
# Everything that comes in is a stranger's text: it is only unpacked, checked and quoted, never run.
import base64, json, os, re, sys, urllib.request, zlib
from datetime import datetime, timedelta, timezone
BOX, REPO, KEY, API = os.environ["BOX"], os.environ["GITHUB_REPOSITORY"], os.environ["GITHUB_TOKEN"], os.environ.get("GITHUB_API_URL", "https://api.github.com")
MOST = 8  # reports in one run, so that nobody can flood the list

def gh(path, data=None):
    r = urllib.request.Request(f"{API}/repos/{REPO}{path}", None if data is None else json.dumps(data).encode(), {"Authorization": "Bearer " + KEY, "Accept": "application/vnd.github+json", "User-Agent": "barely-airworthy-logs"})
    with urllib.request.urlopen(r, timeout=30) as a: return json.load(a)

def reports(lines):
    parts = {}
    for l in lines:
        try: m = json.loads(l)
        except ValueError: continue
        q = re.fullmatch(r"BA1 ([0-9a-f]{12}) (\d{1,2}) (\d{1,2}) ([A-Za-z0-9+/=]+)", m.get("message", "").strip()) if isinstance(m, dict) and m.get("event") == "message" else None
        if not q or not 1 <= int(q[2]) <= int(q[3]) <= 24: continue
        parts.setdefault((q[1], int(q[3])), {})[int(q[2])] = q[4]
    for (uid, n), p in parts.items():
        if len(p) != n: continue  # the rest may still be on its way
        try: text = zlib.decompressobj(31).decompress(base64.b64decode("".join(p[i + 1] for i in range(n)), validate=True), 2_000_000).decode("utf-8", "replace")
        except (ValueError, zlib.error): continue
        if text.startswith("Barely Airworthy "): yield uid, "".join(c for c in text if c in "\n\t" or c.isprintable()).replace("```", "'''")

def title(text):
    head = re.match(r"Barely Airworthy (\d+), (\w+)", text); fault = re.search(r"^\[×\d+\] (.*)", text, re.M); fault = re.sub(r"[@#`<>\[\]]", "", fault[1]).strip()[:90] if fault else "Gra się cięła" if "\nGra ostatnio się cięła." in text[:900] else "bez błędu w logu"
    return f"{fault} (wersja {head[1]}, {head[2]})" if head else f"Log: {fault}"

def main():
    with urllib.request.urlopen(urllib.request.Request(BOX + "/json?poll=1&since=12h", headers={"User-Agent": "barely-airworthy-logs"}), timeout=60) as a: new = list(reports(a.read(20_000_000).decode("utf-8", "replace").splitlines()))
    if not new: print("nic nowego"); return
    since = (datetime.now(timezone.utc) - timedelta(hours=14)).strftime("%Y-%m-%dT%H:%M:%SZ"); seen = " ".join((x.get("body") or "") for x in gh(f"/issues?state=all&per_page=100&since={since}") + gh(f"/issues/comments?per_page=100&since={since}"))
    known = {x["title"]: x["number"] for x in gh("/issues?state=open&labels=log&per_page=100")}; k = 0
    for uid, text in new:
        if uid in seen: continue
        if k >= MOST: print("reszta następnym razem"); break
        k += 1; t = title(text); pages = [text[i:i + 60000] for i in range(0, len(text), 60000)][:12]; body = [f"<!-- {uid} -->\n```\n{p}\n```\n" for p in pages]  # a whole log is longer than one entry may be
        if t in known: gh(f"/issues/{known[t]}/comments", {"body": body[0]})  # the same fault again: one list entry
        else: known[t] = gh("/issues", {"title": t, "body": body[0], "labels": ["log"]})["number"]
        for more in body[1:]: gh(f"/issues/{known[t]}/comments", {"body": more})
    print("zgłoszeń:", k)

if __name__ == "__main__": main()
