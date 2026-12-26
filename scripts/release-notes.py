"""Extract the two Markdown sections for a build, or the latest public release."""
import datetime
from pathlib import Path
import re
import sys


def read_log(path):
    sections = {}
    parts = re.split(r"^## \[", path.read_text(encoding="utf-8"), flags=re.M)
    for part in parts[1:]:
        title, _, body = part.partition("\n")
        match = re.fullmatch(r"(\d+\.\d+(?:\.\d+)?)\](?: - (\d{4}-\d{2}-\d{2}))?", title.strip())
        if not match:
            sys.exit(f"{path}: invalid heading ## [{title}")
        version, date = match.groups()
        if version in sections or not body.strip():
            sys.exit(f"{path}: duplicate or empty section for {version}")
        if date:
            try:
                published = datetime.date.fromisoformat(date)
            except ValueError:
                sys.exit(f"{path}: invalid App Store date for {version}")
            if published > datetime.datetime.now(datetime.timezone.utc).date():
                sys.exit(f"{path}: {version} has a future App Store date")
        sections[version] = (date, body.strip())
    return sections


english = read_log(Path("CHANGELOG.md"))
chinese = read_log(Path("CHANGELOG.zh.md"))
if [(v, d) for v, (d, _) in english.items()] != [(v, d) for v, (d, _) in chinese.items()]:
    sys.exit("CHANGELOG.md and CHANGELOG.zh.md must list the same versions and dates in the same order")

# Builds supply MARKETING_VERSION, which may still be under review.
# Publication takes the first dated entry, skipping any pending submissions.
version = sys.argv[1] if len(sys.argv) > 1 else next((v for v, (d, _) in english.items() if d), None)
if version not in english:
    sys.exit(f"No matching release notes for {version or 'an App Store release'}")
for filename, sections in [("notes.md", english), ("notes.zh.md", chinese)]:
    Path(filename).write_text(sections[version][1] + "\n", encoding="utf-8")
print(version)
